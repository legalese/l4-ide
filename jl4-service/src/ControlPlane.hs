{-# LANGUAGE DataKinds #-}
{-# LANGUAGE TypeOperators #-}

module ControlPlane (
  ControlPlaneApi,
  DeploymentStatusResponse (..),
  UpdateStatusResponse (..),
  controlPlaneHandler,
  -- Individual handlers (re-exported for short routes)
  getDeploymentHandler,
  putDeploymentHandler,
  getUpdateStatusHandler,
  deleteDeploymentHandler,
  -- Version helpers (exported for testing)
  nextDeploymentVersion,
  parseVersionCounts,
  -- Deployment-id rules (exported for testing)
  deploymentIdError,
  maxDeploymentIdLength,
) where

import qualified BundleStore
import L4.FunctionSchema (Parameters (..))
import Compatibility (FnIface, ifaceFromFunction, ifaceFromSummary, detectBreakingChanges, detectDefaultChanges)
import Compiler (compileBundle, computeVersion)
import qualified Version
import DeploymentLoader (triggerCompilationIfPending, withCompileMemoryLimit)
import Ledger (refuseIfInstancesHeld, whyHeld, withCreationLock)
import Ledger.Kept (KeptReport (..), keptUnderOtherRules, refusalText, reportFields)
import Ledger.Service (LedgerService (..))
import Logging (logInfo, logWarn)
import Options (Options (..))
import Shared (jsonError, encodeMetadataCache, visibleRefused)
import Types

import Control.Applicative ((<|>))
import Control.Concurrent.Async (async)
import Control.Concurrent.MVar (withMVar)
import Control.Concurrent.STM (atomically, modifyTVar', readTVar, readTVarIO, retry)
import Control.Monad (forM_, unless, when)
import Control.Monad.IO.Class (liftIO)
import Control.Monad.Trans.Reader (asks)
import qualified Codec.Archive.Zip as Zip
import Data.Aeson (FromJSON, ToJSON, toJSON, (.=))
import qualified Data.Aeson as Aeson
import qualified Data.ByteString.Lazy as LBS
import Data.Char (isAlphaNum)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Text.Encoding
import qualified Data.Text.Read as Text.Read
import Data.Maybe (fromMaybe)
import Data.Time (UTCTime, diffUTCTime, getCurrentTime)
import Data.UUID.V4 (nextRandom)
import qualified Data.UUID as UUID
import GHC.Generics (Generic)
import Servant
import Servant.Multipart
import Control.Exception (SomeException, catch, displayException)
import GHC.IO.Exception (AllocationLimitExceeded (..))
import System.Timeout (timeout)

-- | Status returned in GET responses.
data DeploymentStatusResponse = DeploymentStatusResponse
  { dsId       :: !Text
  , dsStatus   :: !Text    -- "pending" | "compiling" | "ready" | "failed"
  , dsMetadata :: !(Maybe DeploymentMetadata)
  , dsError    :: !(Maybe Text)
  , dsUpdateId :: !(Maybe Text)
  -- ^ Set only by POST/PUT: the id of the async deploy/update job to
  -- poll via @GET \/deployments\/{id}\/updates\/{updateId}@.
  }
  deriving stock (Show, Generic)

-- | A status response with no associated update job (GET / list).
mkStatus :: Text -> Text -> Maybe DeploymentMetadata -> Maybe Text -> DeploymentStatusResponse
mkStatus i s m e = DeploymentStatusResponse i s m e Nothing

instance ToJSON DeploymentStatusResponse where
  toJSON ds = Aeson.object $
    [ "id"       .= ds.dsId
    , "status"   .= ds.dsStatus
    ] <> maybe [] (\m -> ["metadata" .= m]) ds.dsMetadata
      <> maybe [] (\e -> ["error" .= e]) ds.dsError
      <> maybe [] (\u -> ["updateId" .= u]) ds.dsUpdateId

instance FromJSON DeploymentStatusResponse where
  parseJSON = Aeson.withObject "DeploymentStatusResponse" $ \o ->
    DeploymentStatusResponse
      <$> (o Aeson..: "id"       <|> o Aeson..: "dsId")
      <*> (o Aeson..: "status"   <|> o Aeson..: "dsStatus")
      <*> (o Aeson..:? "metadata" <|> o Aeson..:? "dsMetadata")
      <*> (o Aeson..:? "error"    <|> o Aeson..:? "dsError")
      <*> (o Aeson..:? "updateId" <|> o Aeson..:? "dsUpdateId")

-- | Status of an async deploy/update job.
data UpdateStatusResponse = UpdateStatusResponse
  { usUpdateId     :: !Text
  , usDeploymentId :: !Text
  , usStatus       :: !Text   -- "compiling" | "applied" | "rejected"
  , usError        :: !(Maybe Text)
  , usNotices      :: ![DefaultChange]
  -- ^ Non-blocking notices: each published default the upload changed (U2
  -- option B, 2026-11-17). Always rendered, @[]@ when there are none or the
  -- job is still compiling; a rejection for a breaking change lists them too.
  , usRefusedExports :: ![RefusedExport]
  -- ^ On an applied job, the @\@export@s the deploy left out, and why. The
  -- deployment's own metadata carries the same list.
  , usKeptContracts :: !(Maybe Aeson.Value)
  -- ^ The contracts that a PUT put under other rules, or was refused for, and
  -- the files that differ ('reportFields'). Left out when there is nothing of
  -- the kind to say.
  }
  deriving stock (Show, Generic)

instance ToJSON UpdateStatusResponse where
  toJSON u = Aeson.object $
    [ "updateId"     .= u.usUpdateId
    , "deploymentId" .= u.usDeploymentId
    , "status"       .= u.usStatus
    , "notices"      .= u.usNotices
    ] <> maybe [] (\e -> ["error" .= e]) u.usError
      <> (if null u.usRefusedExports then [] else ["refusedExports" .= u.usRefusedExports])
      <> maybe [] (\k -> ["keptContracts" .= k]) u.usKeptContracts

instance FromJSON UpdateStatusResponse where
  parseJSON = Aeson.withObject "UpdateStatusResponse" $ \o ->
    UpdateStatusResponse
      <$> o Aeson..: "updateId"
      <*> o Aeson..: "deploymentId"
      <*> o Aeson..: "status"
      <*> o Aeson..:? "error"
      <*> (o Aeson..:? "notices" Aeson..!= [])
      <*> o Aeson..:? "refusedExports" Aeson..!= []
      <*> o Aeson..:? "keptContracts"

-- | The control plane API for managing deployments.
type ControlPlaneApi =
       "deployments" :> MultipartForm Mem (MultipartData Mem) :> Verb 'POST 202 '[JSON] DeploymentStatusResponse
  :<|> "deployments" :> QueryParam "functions" Text :> QueryParam "scope" Text :> Get '[JSON] [DeploymentStatusResponse]
  :<|> "deployments" :> Capture "deploymentId" Text :> "updates" :> Capture "updateId" Text :> Get '[JSON] UpdateStatusResponse
  :<|> "deployments" :> Capture "deploymentId" Text :> QueryParam "functions" Text :> Get '[JSON] DeploymentStatusResponse
  :<|> "deployments" :> Capture "deploymentId" Text :> QueryParam "applyToKeptContracts" Bool :> MultipartForm Mem (MultipartData Mem) :> Verb 'PUT 202 '[JSON] DeploymentStatusResponse
  :<|> "deployments" :> Capture "deploymentId" Text :> DeleteNoContent

-- | Combined handler for the control plane.
controlPlaneHandler :: Visibility -> ServerT ControlPlaneApi AppM
controlPlaneHandler vis =
       postDeploymentHandler vis
  :<|> getDeploymentsHandler vis
  :<|> getUpdateStatusHandler vis
  :<|> getDeploymentHandler vis
  :<|> putDeploymentHandler vis
  :<|> deleteDeploymentHandler

-- | POST /deployments — create or overwrite a deployment.
--
-- Ungated (no backwards-compatibility check — that is PUT's job) but
-- non-destructive: the work runs as an async job and the old version
-- (if the id already exists) keeps serving until the job applies; a
-- brand-new id simply does not exist until then. Returns 202 with an
-- @updateId@ to poll, or "ready" immediately on a content-hash dedupe.
postDeploymentHandler :: Visibility -> MultipartData Mem -> AppM DeploymentStatusResponse
postDeploymentHandler vis multipart = do
  env <- asks id

  -- Extract deployment ID (from multipart field or generate UUID)
  deployId <- case lookupInput "id" multipart of
    Right idText | not (Text.null idText) -> do
      validateDeploymentId idText
      pure (DeploymentId idText)
    _ -> liftIO $ DeploymentId . Text.pack . UUID.toString <$> nextRandom

  liftIO $ logInfo env.logger "Deployment requested"
    [("deploymentId", toJSON deployId.unDeploymentId)]

  sourceMap <- extractSourcesFromMultipart multipart
  let mDesc = extractDescription multipart
      version = computeVersion sourceMap

  -- A pending deployment (lazy-load) is compiled first, from its stored
  -- sources, by this binary, as an eager startup would have compiled it, so a
  -- POST over it is answered as in eager mode: an identical bundle is the
  -- deployment as it stands, and the version bump compares interfaces of this
  -- binary, not the cached metadata of the one that wrote the store
  -- (STALEMENU, Meng, 2026-11-18).
  settlePending deployId
  registry <- liftIO $ readTVarIO env.deploymentRegistry
  -- The recompile shortcut is keyed on the CONTENT hash, so it must also be
  -- keyed on the requested id. Matching content alone meant that asking for a
  -- new deployment whose bytes happened to equal an existing one returned HTTP
  -- 202 naming the OTHER deployment, with its metadata, and created nothing: a
  -- subsequent @GET /deployments/<the id you asked for>@ 404s. Documented as
  -- "skips recompilation", it actually skipped deployment creation. Deploying
  -- the same bundle twice under two names is exactly what you do to compare
  -- them, and the caller had no way to tell it had not happened.
  --
  -- An upload without an id was given a fresh UUID above, so it never matches
  -- here: it always compiles and takes a deployment slot (README, "Validation
  -- rules").
  --
  -- A deployment stored by an earlier build that holds an IMPORT below a §
  -- heading is restored with that error let through ('DeploymentLoader'), and
  -- its version is that of the stored sources, so the same bytes posted again
  -- under its id are answered here too, as the deployment as it stands, and
  -- are not compiled or refused. A PUT of them is compiled, and refused, as is
  -- a POST of them under another id or with any change.
  case Map.lookup deployId registry of
    Just (DeploymentReady _ existingMeta)
      | existingMeta.metaVersion == version ->
        -- Identical sources already deployed UNDER THIS ID — no recompile, no job.
        -- The metadata is filtered by the visibility headers, as GET's is,
        -- with the full function detail this answer always carried.
        let fnMode = if vis.showFunctions then FnFull else FnNone
        in pure (mkStatus deployId.unDeploymentId "ready" (Just (visibleMeta vis fnMode existingMeta)) Nothing)
    _ -> do
      let cfg = env.options
          isNew = not (Map.member deployId registry)
      when (isNew && Map.size registry >= cfg.maxDeployments) $
        throwError err400 { errBody = jsonError "Maximum deployment limit reached" }
      -- A POST with the id of a deployment the instance ledger holds
      -- instances of would put another contract under their rows, ungated
      -- (OPERATIONAL-LOWERING-SPEC R-O5). Asked when the POST arrives, and again
      -- when its job is about to save, for an instance that was made meanwhile.
      refuseIfInstancesHeld deployId.unDeploymentId overwritten

      now <- liftIO getCurrentTime
      let storedMeta = BundleStore.StoredMetadata
            { BundleStore.smVersion = version
            , BundleStore.smCreatedAt = Text.pack (show now)
            , BundleStore.smDescription = mDesc
            -- Version strings are computed + stamped in by runDeployJob,
            -- which can see the previously-deployed metadata.
            , BundleStore.smServiceVersion = Nothing
            , BundleStore.smDeploymentVersion = Nothing
            }
      jobId <- liftIO $ newJob env deployId
      _ <- liftIO $ async $
        runDeployJob env deployId jobId sourceMap storedMeta mDesc Nothing False
      pure DeploymentStatusResponse
        { dsId = deployId.unDeploymentId
        , dsStatus = "compiling"
        , dsMetadata = Nothing
        , dsError = Nothing
        , dsUpdateId = Just jobId
        }

-- | GET /deployments — list all deployments.
-- ?functions=simple → include function name + description in metadata (like GET .../functions)
-- ?functions=full   → include full function details (parameters, returnType, section) in metadata
-- ?scope=pattern    → filter by deployment pattern (e.g. "classics", "classics,test-rules")
-- All function data gated by X-Include-Functions header — if false, ?functions is ignored.
getDeploymentsHandler :: Visibility -> Maybe Text -> Maybe Text -> AppM [DeploymentStatusResponse]
getDeploymentsHandler vis mFunctions mScope = do
  env <- asks id
  liftIO $ logInfo env.logger "Deployments listed"
    [("functions", toJSON mFunctions), ("scope", toJSON mScope)]
  registry <- liftIO $ readTVarIO env.deploymentRegistry
  let debugMode = env.options.debug
      fnMode = parseFnMode vis mFunctions

  let allResponses = map (\(did, state) ->
        stateToResponse debugMode vis fnMode did state
        ) (Map.toList registry)

  pure $ case mScope of
    Nothing -> allResponses
    Just scope -> filter (matchesDeploymentScope scope) allResponses
 where
  matchesDeploymentScope scope resp =
    let patterns = Text.splitOn "," scope
    in any (\pat ->
      let trimmed = Text.strip pat
          (depPat, _rest) = Text.breakOn "/" trimmed
      in depPat == "*" || depPat == resp.dsId
      ) patterns

-- | Function detail level in deployment responses.
data FnMode = FnNone | FnSimple | FnFull

-- | Parse the @?functions@ query parameter, honouring the visibility gate.
-- Defaults to 'FnSimple' (name + description) when unset or unrecognised.
parseFnMode :: Visibility -> Maybe Text -> FnMode
parseFnMode vis mFunctions
  | not vis.showFunctions = FnNone
  | otherwise = case mFunctions of
      Just "full" -> FnFull
      Just "none" -> FnNone
      _           -> FnSimple

-- | Strip parameters from a FunctionSummary (for ?functions=simple).
simplify :: FunctionSummary -> FunctionSummary
simplify fs = fs
  { fsParameters = MkParameters Map.empty []
  , fsSourceFile = Nothing
  }

-- | GET /deployments/{id} — get deployment status.
-- If the deployment is Pending (lazy-load), compiles it synchronously
-- before returning the response.
-- ?functions=full → include full function details (parameters, returnType, section)
-- ?functions=none → omit functions from metadata
-- default        → simple function list (name + description)
getDeploymentHandler :: Visibility -> Text -> Maybe Text -> AppM DeploymentStatusResponse
getDeploymentHandler vis deployIdText mFunctions = do
  env <- asks id
  let deployId = DeploymentId deployIdText
      fnMode = parseFnMode vis mFunctions
  liftIO $ logInfo env.logger "Deployment retrieved"
    [("deploymentId", toJSON deployIdText), ("functions", toJSON mFunctions)]
  registry <- liftIO $ readTVarIO env.deploymentRegistry
  case Map.lookup deployId registry of
    Nothing -> throwError err404
    Just (DeploymentPending _) -> do
      triggerCompilationIfPending deployId
      -- Re-read: compilation is synchronous, state is now Ready or Failed
      registry' <- liftIO $ readTVarIO env.deploymentRegistry
      case Map.lookup deployId registry' of
        Nothing -> throwError err404
        Just state' -> pure (stateToResponse env.options.debug vis fnMode deployId state')
    Just state -> pure (stateToResponse env.options.debug vis fnMode deployId state)

-- | GET /deployments/{id}/updates/{updateId} — poll an async
-- deploy/update job. Independent of the live deployment: a job's
-- progress or failure never changes what GET /deployments/{id} reports.
getUpdateStatusHandler :: Visibility -> Text -> Text -> AppM UpdateStatusResponse
getUpdateStatusHandler vis deployIdText jobId = do
  env <- asks id
  now <- liftIO getCurrentTime
  liftIO $ atomically $ modifyTVar' env.updateJobs (pruneJobs now)
  jobs <- liftIO $ readTVarIO env.updateJobs
  case Map.lookup jobId jobs of
    Just j | j.ujDeploymentId == deployIdText ->
      pure UpdateStatusResponse
        { usUpdateId = jobId
        , usDeploymentId = j.ujDeploymentId
        , usStatus = case j.ujStatus of
            JobCompiling      -> "compiling"
            JobApplied {}     -> "applied"
            JobRejected {}    -> "rejected"
            JobRefusedForKept {} -> "rejected"
        , usError = case j.ujStatus of
            JobRejected m _ -> Just m
            JobRefusedForKept report _ -> Just (refusalText vis.showFiles report)
            _               -> Nothing
        , usNotices = case j.ujStatus of
            JobApplied _ ns _ -> ns
            JobRejected _ ns  -> ns
            JobRefusedForKept _ ns -> ns
            JobCompiling      -> []
        , usRefusedExports = case j.ujStatus of
            JobApplied rs _ _ -> visibleRefused vis rs
            _                 -> []
        , usKeptContracts = reportFields vis.showFiles <$> case j.ujStatus of
            JobApplied _ _ kept -> kept
            JobRefusedForKept report _ -> Just report
            _                   -> Nothing
        }
    _ -> throwError err404

-- | PUT /deployments/{id} — update an existing deployment.
--
-- Enforces the backwards-compatibility gate. Runs as an async job (202
-- + updateId to poll); the old version keeps serving and nothing is
-- persisted or swapped unless the new bundle compiles and is compatible.
--
-- While the instance ledger keeps a contract of the deployment, an update that
-- differs in any rule file is a 409 before anything is compiled, unless the
-- caller insists with @applyToKeptContracts=true@, as a query parameter or a
-- field of the upload ("Ledger.Kept"). The job asks again before it saves.
putDeploymentHandler :: Visibility -> Text -> Maybe Bool -> MultipartData Mem -> AppM DeploymentStatusResponse
putDeploymentHandler vis deployIdText mInsist multipart = do
  env <- asks id
  let deployId = DeploymentId deployIdText

  liftIO $ logInfo env.logger "Deployment update requested"
    [("deploymentId", toJSON deployIdText)]

  validateDeploymentId deployIdText
  insist <- (fromMaybe False mInsist ||) <$> extractInsist multipart

  -- Must already exist. Capture its description (so a source-only PUT
  -- preserves it) and its current interface (for the compat gate).
  --
  -- A pending deployment (lazy-load) is compiled first, from its stored
  -- sources, by this binary, so the gate compares the new bundle with what the
  -- old one compiles to now, as in eager mode, and not with the cached metadata
  -- of the binary that wrote the store (STALEMENU, Meng, 2026-11-18). If the old
  -- sources no longer compile, the deployment is failed, as an eager startup
  -- would have left it, and the gate skips it as it skips any failed deployment
  -- (assumed, not ruled).
  settlePending deployId
  registry <- liftIO $ readTVarIO env.deploymentRegistry
  (existingDesc, mOldIfaces) <- case Map.lookup deployId registry of
    Nothing -> throwError err404
    Just st -> pure (stateDescription st, currentIfaces st)

  sourceMap <- extractSourcesFromMultipart multipart
  let mDesc = extractDescription multipart <|> existingDesc

  unless insist $
    liftIO (keptUnderOtherRules env.ledger env.bundleStore deployIdText sourceMap) >>= mapM_ \report -> do
      liftIO $ logWarn env.logger "Deployment update refused: it has kept contracts"
        [("deploymentId", toJSON deployIdText), ("keptContracts", reportFields False report)]
      -- not known which contracts there are: a 503, as for a DELETE
      throwError (either (const err503) (const err409) report.contracts)
        { errBody = Aeson.encode (Aeson.object
            ["error" .= refusalText vis.showFiles report, "keptContracts" .= reportFields vis.showFiles report])
        , errHeaders = [("Content-Type", "application/json")] }

  now <- liftIO getCurrentTime
  let version = computeVersion sourceMap
      storedMeta = BundleStore.StoredMetadata
        { BundleStore.smVersion = version
        , BundleStore.smCreatedAt = Text.pack (show now)
        , BundleStore.smDescription = mDesc
        , BundleStore.smServiceVersion = Nothing
        , BundleStore.smDeploymentVersion = Nothing
        }
  jobId <- liftIO $ newJob env deployId
  _ <- liftIO $ async $
    runDeployJob env deployId jobId sourceMap storedMeta mDesc
      (Just (fromMaybe [] mOldIfaces)) insist
  pure DeploymentStatusResponse
    { dsId = deployId.unDeploymentId
    , dsStatus = "compiling"
    , dsMetadata = Nothing
    , dsError = Nothing
    , dsUpdateId = Just jobId
    }

-- | DELETE /deployments/{id} — remove a deployment
deleteDeploymentHandler :: Text -> AppM NoContent
deleteDeploymentHandler deployIdText = do
  env <- asks id
  let deployId = DeploymentId deployIdText

  -- Remove from registry
  registry <- liftIO $ readTVarIO env.deploymentRegistry
  case Map.lookup deployId registry of
    Nothing -> throwError err404
    -- Not while the instance ledger holds instances of it (R-O5), checked
    -- and deleted under the lock an instance is created under.
    Just _ -> withCreationLock do
      refuseIfInstancesHeld deployIdText "deleted"
      ok <- liftIO $ BundleStore.deleteBundle env.bundleStore (deployId.unDeploymentId)
      if ok
        then do
          liftIO $ atomically $ modifyTVar' env.deploymentRegistry $
            Map.delete deployId
          liftIO $ logInfo env.logger "Deployment deleted"
            [("deploymentId", toJSON deployId.unDeploymentId)]
          pure NoContent
        else do
          liftIO $ logWarn env.logger "Deployment directory not fully removed, retry later"
            [("deploymentId", toJSON deployId.unDeploymentId)]
          throwError err409 { errBody = jsonError "Could not remove deployment files — retry later" }

-- ----------------------------------------------------------------------------
-- Async deploy/update jobs
-- ----------------------------------------------------------------------------

-- | Retention for terminal (applied/rejected) jobs, in seconds. Long
-- enough for any client poll loop; in-flight ('JobCompiling') jobs are
-- never pruned.
jobRetentionSeconds :: Double
jobRetentionSeconds = 600

-- | Drop terminal jobs older than the retention window. Bounds the map
-- to in-flight jobs plus recently-finished ones.
pruneJobs :: UTCTime -> Map Text UpdateJob -> Map Text UpdateJob
pruneJobs now = Map.filter keep
 where
  keep j = case j.ujStatus of
    JobCompiling -> True
    _            -> realToFrac (diffUTCTime now j.ujUpdatedAt) < jobRetentionSeconds

-- | Register a fresh 'JobCompiling' job and return its id.
newJob :: AppEnv -> DeploymentId -> IO Text
newJob env deployId = do
  jobId <- Text.pack . UUID.toString <$> nextRandom
  now <- getCurrentTime
  atomically $ modifyTVar' env.updateJobs $
    pruneJobs now . Map.insert jobId (UpdateJob deployId.unDeploymentId JobCompiling now)
  pure jobId

-- | Transition a job to a terminal (or any) status.
setJob :: AppEnv -> Text -> UpdateJobStatus -> IO ()
setJob env jobId st = do
  now <- getCurrentTime
  atomically $ modifyTVar' env.updateJobs $
    pruneJobs now . Map.adjust (\j -> j { ujStatus = st, ujUpdatedAt = now }) jobId

-- | The background worker shared by POST and PUT: compile (bounded by
-- the configured time + memory limits), optionally enforce the
-- backwards-compatibility gate, and on success persist + swap the live
-- deployment. Nothing is persisted or swapped on rejection, so the old
-- version (if any) keeps serving untouched.
--
-- @mGate@: 'Just' old interfaces ⇒ enforce the compat gate (PUT);
-- 'Nothing' ⇒ ungated (POST create/overwrite).
--
-- Whether a contract is kept is asked here too, last, and under the lock that
-- an instance is made under, so that none is made between the answer and the
-- new rules. An event takes no such lock: one that is being decided while an
-- update that the caller insisted on goes live can have been decided under the
-- old rules, and is read under the new ones from then on, like all that came
-- before it.
runDeployJob
  :: AppEnv
  -> DeploymentId
  -> Text                        -- ^ job id
  -> Map FilePath Text           -- ^ sources
  -> BundleStore.StoredMetadata
  -> Maybe Text                  -- ^ description to stamp into metadata
  -> Maybe [FnIface]             -- ^ compat gate (PUT) or Nothing (POST)
  -> Bool                        -- ^ insist: a PUT goes live over kept contracts too
  -> IO ()
runDeployJob env deployId jobId sourceMap storedMeta mDesc mGate insist = do
  let cfg = env.options
      compileTimeoutMicros = cfg.compileTimeout * 1_000_000
      -- The limit is lifted when the compile ends: everything below runs on
      -- this thread too, outside the compile's 'catch' (smucclaw/l4-ide#1131).
      compileLimited = withCompileMemoryLimit cfg.maxCompileMemoryMb
        (compileBundle env.logger deployId.unDeploymentId sourceMap)
      reject notices msg = do
        logWarn env.logger "Deploy job rejected"
          [ ("deploymentId", toJSON deployId.unDeploymentId)
          , ("jobId", toJSON jobId)
          , ("reason", toJSON msg)
          ]
        setJob env jobId (JobRejected msg notices)
  mResult <- timeout compileTimeoutMicros compileLimited
    `catch` \AllocationLimitExceeded -> pure Nothing
  case mResult of
    Nothing ->
      reject [] "Update rejected: compilation timed out or exceeded the memory limit"
    Just (Left err) ->
      reject [] ("Update rejected: compilation failed: " <> err)
    Just (Right (fns, meta0)) -> do
      reg0 <- readTVarIO env.deploymentRegistry
      let newIfaces = map (ifaceFromFunction . (.fnImpl)) (Map.elems fns)
          -- A live rule that this bundle leaves out because its @export is
          -- now refused is a removed rule to its callers; say why it went.
          refusedWhy n = case [r | r <- meta0.metaRefusedExports, r.reName == n] of
            (r : _) -> ": " <> Text.intercalate "; " r.reReasons
            [] -> ""
          explain msg = case Text.stripSuffix " removed" =<< Text.stripPrefix "rule " msg of
            Just n -> msg <> refusedWhy n
            Nothing -> msg
          breaking = map explain $ maybe [] (`detectBreakingChanges` newIfaces) mGate
          -- The interface a changed default is reported against: the gate's
          -- (PUT), or, for the ungated POST that overwrites a deployment, what
          -- the registry holds now. A brand-new deployment has none, so no
          -- notice. Notices never block: only 'breaking' does (U2 option B).
          mPrevIfaces = mGate <|> (currentIfaces =<< Map.lookup deployId reg0)
          notices = maybe [] (`detectDefaultChanges` newIfaces) mPrevIfaces
      case breaking of
        (_:_) ->
          reject notices $ "Update rejected — it would break existing integrations: "
                     <> Text.intercalate "; " breaking
        [] -> unlessKept (reject notices) (setJob env jobId . (`JobRefusedForKept` notices)) \kept -> do
          -- Compute the deployment version from the previously-deployed
          -- metadata (read live from the registry — the old deployment keeps
          -- serving until we swap below). RUNNING bumps on every applied
          -- deploy; BREAKING bumps when this deploy's interface is breaking vs
          -- the previous one (only reachable via the ungated POST/overwrite
          -- path, since gated PUTs reject breaking changes above). First deploy
          -- → {major}.0.0. Counters never reset and are restored from
          -- StoredMetadata across restarts.
          reg <- readTVarIO env.deploymentRegistry
          let mPrevMeta = case Map.lookup deployId reg of
                Just (DeploymentReady _ m)        -> Just m
                Just (DeploymentPending (Just m)) -> Just m
                _                                 -> Nothing
              -- Bump the BREAKING/RUNNING components by string-editing the
              -- previous deployment version (no separate counter fields are
              -- stored). RUNNING +1 on every applied deploy; BREAKING +1 when
              -- this deploy is breaking vs the previous interface (only
              -- reachable via the ungated POST/overwrite path — gated PUTs
              -- reject breaking changes above). First deploy → {major}.0.0.
              -- a changed default ('notices') is not breaking: it does not
              -- move the BREAKING counter (U2 option B, 2026-11-17)
              isBreaking = case mPrevMeta of
                Nothing -> False
                Just pm -> not (null (detectBreakingChanges
                  (map ifaceFromSummary pm.metaFunctions) newIfaces))
              svcVersion = Version.serviceVersion
              depVersion = nextDeploymentVersion
                Version.serviceMajor
                (fmap (.metaDeploymentVersion) mPrevMeta)
                isBreaking
              meta = meta0
                { metaDescription = mDesc
                , metaServiceVersion = svcVersion
                , metaDeploymentVersion = depVersion
                }
              storedMeta' = storedMeta
                { BundleStore.smServiceVersion = Just svcVersion
                , BundleStore.smDeploymentVersion = Just depVersion
                }
          BundleStore.saveBundle env.bundleStore deployId.unDeploymentId sourceMap storedMeta'
          BundleStore.saveMetadataCache env.bundleStore deployId.unDeploymentId (encodeMetadataCache meta)
            `catch` \(e :: SomeException) ->
              logWarn env.logger "Failed to save metadata cache (non-fatal)"
                [ ("deploymentId", toJSON deployId.unDeploymentId)
                , ("error", toJSON (displayException e))
                ]
          atomically $ modifyTVar' env.deploymentRegistry $
            Map.insert deployId (DeploymentReady fns meta)
          setJob env jobId (JobApplied meta.metaRefusedExports notices kept)
          forM_ kept \report ->
            logWarn env.logger "New rules applied to kept contracts, because the caller insisted"
              [ ("deploymentId", toJSON deployId.unDeploymentId)
              , ("jobId", toJSON jobId)
              , ("keptContracts", reportFields False report)
              ]
          logInfo env.logger "Deploy job applied"
            [ ("deploymentId", toJSON deployId.unDeploymentId)
            , ("jobId", toJSON jobId)
            , ("defaultsChanged", toJSON (length notices))
            ]
 where
  did = deployId.unDeploymentId
  unlessKept refuseOverwrite refuseUpdate goLive = locked case mGate of
    Nothing -> whyHeld env did overwritten >>= maybe (goLive Nothing) (refuseOverwrite . snd)
    Just _ -> keptUnderOtherRules env.ledger env.bundleStore did sourceMap >>= \case
      Just report | not insist -> do
        logWarn env.logger "Deploy job refused: the deployment has kept contracts"
          [("deploymentId", toJSON did), ("jobId", toJSON jobId), ("keptContracts", reportFields False report)]
        refuseUpdate report
      kept -> goLive kept
  locked act = maybe act (\ldg -> withMVar ldg.creationLock (const act)) env.ledger

-- ----------------------------------------------------------------------------
-- Helpers
-- ----------------------------------------------------------------------------

-- | What a @POST@ would do to a deployment that is there, for the refusal.
overwritten :: Text
overwritten = "overwritten by an ungated POST (PUT updates it through the compatibility check)"

-- | Parse the BREAKING and RUNNING components out of a
-- @MAJOR.BREAKING.RUNNING@ deployment-version string. Returns @(0, 0)@ for an
-- empty/malformed string (e.g. a first deploy, or metadata predating
-- versioning), so the caller can bump from a clean baseline.
parseVersionCounts :: Text -> (Int, Int)
parseVersionCounts v = case Text.splitOn "." v of
  (_ : b : r : _) -> (readInt b, readInt r)
  _               -> (0, 0)
 where
  readInt t = case Text.Read.decimal t of
    Right (n, _) -> n
    Left _       -> 0

-- | Compute the next @MAJOR.BREAKING.RUNNING@ deployment version by
-- string-editing the previous one. The previous BREAKING/RUNNING counters are
-- parsed out of @mPrev@ (the previously-deployed version string, 'Nothing' on
-- the first deploy). RUNNING bumps on every applied deploy; BREAKING bumps when
-- @isBreaking@. MAJOR always reflects the current service major, so a service
-- major bump is picked up without resetting the counters. First deploy →
-- @{major}.0.0@.
nextDeploymentVersion :: Int -> Maybe Text -> Bool -> Text
nextDeploymentVersion major mPrev isBreaking =
  let (breaking, running) = case mPrev of
        Nothing   -> (0, 0)
        Just prev ->
          let (b, r) = parseVersionCounts prev
          in (b + (if isBreaking then 1 else 0), r + 1)
  in Text.intercalate "." (map (Text.pack . show) [major, breaking, running])

-- | Convert DeploymentState to a response.
-- In non-debug mode, error details are hidden.
-- Visibility controls which fields are included in the response.
stateToResponse :: Bool -> Visibility -> FnMode -> DeploymentId -> DeploymentState -> DeploymentStatusResponse
stateToResponse debugMode vis fnMode (DeploymentId did) = \case
  DeploymentPending mCachedMeta ->
    mkStatus did "pending" (visibleMeta vis fnMode <$> mCachedMeta) Nothing
  DeploymentCompiling -> mkStatus did "compiling" Nothing Nothing
  DeploymentReady _ meta ->
    mkStatus did "ready" (Just (visibleMeta vis fnMode meta)) Nothing
  DeploymentFailed err ->
    let errorMsg = if debugMode then Just err else Just "Compilation failed"
    in mkStatus did "failed" Nothing errorMsg

-- | Deployment metadata as far as the request may see it: functions at the
-- detail asked for (none without function visibility), files only with file
-- visibility, and the refused exports by 'visibleRefused' (none without
-- function visibility, and without their files without file visibility).
visibleMeta :: Visibility -> FnMode -> DeploymentMetadata -> DeploymentMetadata
visibleMeta vis fnMode meta = meta
  { metaFunctions = case fnMode of
      FnNone -> []
      FnSimple -> map simplify meta.metaFunctions
      FnFull -> meta.metaFunctions
  , metaFiles = if vis.showFiles then meta.metaFiles else []
  , metaRefusedExports = visibleRefused vis meta.metaRefusedExports
  }

-- | Validate a deployment ID: see 'deploymentIdError' for the rules.
-- | Reserved words that cannot be used as deployment IDs.
-- These correspond to top-level route segments in the API.
reservedWords :: [Text]
reservedWords = ["health", "deployments", "openapi.json"]

-- | The length bound on a deployment id, and why it is what it is.
--
-- It was 36, with the comment "(UUID length)" -- which sized the bound to the
-- id the service GENERATES when a caller omits one, rather than to anything the
-- service needs. The id is used as one path component under the store and as
-- one URL segment, and both admit far more: POSIX caps a filename component at
-- 255 bytes. So 36 refused perfectly serviceable ids for no reason. The `go`
-- orchestrator names deployments `<subject>-<run-id>`; that is 29 characters
-- for subject `regcf` and 37 for `sg-succession`, so the second subject to use
-- the orchestrator was rejected with HTTP 400 by a healthy service.
--
-- 128 keeps a real bound -- an unbounded path component is still worth
-- refusing -- while leaving room for a descriptive, traceable id. RAISING a
-- limit is backwards compatible: every id that validated before validates now.
--
-- The checks that do the actual safety work are the other four, and none of
-- them moved: the reserved-word list guards top-level route segments, and the
-- dot-prefix, `..` and charset rules guard path traversal.
maxDeploymentIdLength :: Int
maxDeploymentIdLength = 128

-- | The deployment-id rules, as a pure function so they can be tested without
-- the app monad. 'Nothing' is valid; 'Just' carries the reason for refusal.
deploymentIdError :: Text -> Maybe Text
deploymentIdError deployId
  | deployId `elem` reservedWords =
      Just "Deployment ID is a reserved word"
  | Text.isPrefixOf "." deployId =
      Just "Deployment ID must not start with a dot"
  | Text.length deployId > maxDeploymentIdLength =
      Just $ "Deployment ID exceeds maximum length of "
          <> Text.pack (show maxDeploymentIdLength) <> " characters"
  | Text.isInfixOf ".." deployId =
      Just "Deployment ID contains invalid sequence"
  | not (BundleStore.isSafeDeploymentId deployId && Text.all isValidIdChar deployId) =
      Just "Deployment ID contains invalid characters (allowed: a-z, A-Z, 0-9, -, _)"
  | otherwise = Nothing
 where
  isValidIdChar c = isAlphaNum c || c == '-' || c == '_'

validateDeploymentId :: Text -> AppM ()
validateDeploymentId deployId =
  case deploymentIdError deployId of
    Nothing -> pure ()
    Just msg -> throwError err400 { errBody = jsonError msg }

-- | Check if a zip entry path is safe: relative, and staying inside the bundle.
isPathSafe :: FilePath -> Bool
isPathSafe = BundleStore.isSafeRelativePath

-- | Maximum stored length of the operator-supplied deployment description.
-- Bounds the downstream system-prompt token budget and the
-- prompt-injection surface.
maxDescriptionLength :: Int
maxDescriptionLength = 1500

-- | Extract and sanitize the optional operator-supplied deployment
-- description ("Intended use") from the multipart form.
-- Trimmed, length-capped, and 'Nothing' when absent or blank.
extractDescription :: MultipartData Mem -> Maybe Text
extractDescription multipart =
  case lookupInput "description" multipart of
    Right raw ->
      let trimmed = Text.strip raw
      in if Text.null trimmed
           then Nothing
           else Just (Text.take maxDescriptionLength trimmed)
    Left _ -> Nothing

-- | The field @applyToKeptContracts@ of the upload: @true@ or @false@, and
-- @false@ when it is absent or empty. Anything else is a 400, so that a slip is
-- not taken for a no.
extractInsist :: MultipartData Mem -> AppM Bool
extractInsist multipart = case Text.toLower . Text.strip <$> lookupInput "applyToKeptContracts" multipart of
  Right "true" -> pure True
  Right t | t `notElem` ["false", ""] -> throwError err400 { errBody = jsonError "applyToKeptContracts is true or false" }
  _ -> pure False

-- | The operator-supplied description currently associated with a
-- deployment state, if any. Used to preserve the description across a
-- source-only PUT that omits the field.
stateDescription :: DeploymentState -> Maybe Text
stateDescription (DeploymentReady _ meta)        = meta.metaDescription
stateDescription (DeploymentPending (Just meta)) = meta.metaDescription
stateDescription _                               = Nothing

-- | Compile a pending (lazy-load) deployment from its stored sources, and wait
-- for one that another request is compiling already, so that what is read from
-- the registry next is ready or failed, as after an eager startup. Waiting is
-- bounded by the compile timeout, and a little more.
settlePending :: DeploymentId -> AppM ()
settlePending deployId = do
  env <- asks id
  triggerCompilationIfPending deployId
  let limit = (env.options.compileTimeout + 5) * 1_000_000
  _ <- liftIO $ timeout limit $ atomically $ do
    reg <- readTVar env.deploymentRegistry
    case Map.lookup deployId reg of
      Just DeploymentCompiling -> retry
      _ -> pure ()
  pure ()

-- | The currently-deployed interface for the backwards-compatibility
-- guard. Uses the live in-memory functions when ready (full schema,
-- including the structured return shape) or the cached metadata when
-- only that is available. 'Nothing' (compiling / failed / no cache)
-- means there is no prior interface to break, so the guard is skipped.
currentIfaces :: DeploymentState -> Maybe [FnIface]
currentIfaces (DeploymentReady fns _)        =
  Just (map (ifaceFromFunction . (.fnImpl)) (Map.elems fns))
currentIfaces (DeploymentPending (Just meta)) =
  Just (map ifaceFromSummary meta.metaFunctions)
currentIfaces _                              = Nothing

-- | Extract sources from a multipart zip upload with validation.
extractSourcesFromMultipart :: MultipartData Mem -> AppM (Map FilePath Text)
extractSourcesFromMultipart multipart = do
  cfg <- asks (.options)

  case lookupFile "sources" multipart of
    Left _ -> throwError $ err400 { errBody = jsonError "Missing 'sources' file field (zip archive)" }
    Right (fileData :: FileData Mem) -> do
      let zipBytes = fdPayload fileData :: LBS.ByteString

      -- Validate zip file size
      when (LBS.length zipBytes > fromIntegral cfg.maxZipSize) $
        throwError $ err400 { errBody = jsonError "Zip archive exceeds maximum size" }

      let archive = Zip.toArchive zipBytes
          entries = Zip.zEntries archive

      -- Validate file count
      when (length entries > cfg.maxFileCount) $
        throwError $ err400 { errBody = jsonError "Zip archive exceeds maximum file count" }

      -- Extract entries with path traversal check
      let l4Entries =
            [ (Zip.eRelativePath entry, Text.Encoding.decodeUtf8 $ LBS.toStrict (Zip.fromEntry entry))
            | entry <- entries
            , not (null (Zip.eRelativePath entry))
            , last (Zip.eRelativePath entry) /= '/'  -- Skip directories
            -- Accept all files, not just .l4, to support imports from any extension
            ]
          unsafePaths = [Zip.eRelativePath entry | entry <- entries, not (isPathSafe (Zip.eRelativePath entry))]

      -- Reject any entry that is not a safe relative path
      when (not (null unsafePaths)) $
        throwError $ err400 { errBody = jsonError "Zip entry path must be relative and stay inside the archive" }

      if null l4Entries
        then throwError $ err400 { errBody = jsonError "Zip archive contains no files" }
        else pure (Map.fromList l4Entries)


