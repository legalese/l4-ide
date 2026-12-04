{-# LANGUAGE DataKinds #-}
{-# LANGUAGE TypeOperators #-}

module DataPlane (
  DataPlaneApi,
  dataPlaneHandler,
  ShortRoutes,
  shortRoutesHandler,
) where

import Backend.Api
import qualified BundleStore
import ControlPlane (DeploymentStatusResponse, getDeploymentHandler, putDeploymentHandler, deleteDeploymentHandler)
import OpenApiDoc (buildOpenApiDoc)
import FileBrowser (ShortFileBrowseApi, shortFileBrowseHandler)
import DeploymentLoader (tryCompileWithTimeout, CompilationResult (..))
import Servant.Multipart
import Backend.DecisionQueryPlan (CachedDecisionQuery (ladderInfo), buildDecisionQueryCacheFromCompiled, queryPlan, QueryPlanResponse)
import Shared (AnnotatedFunctionSummary (..), buildPropertyReverseMap, remapArguments, sanitizePropertyName)
import Backend.Jl4 (CompiledModule (..))
import DeonticTrace (isDeonticFunction, isStrayTraceField, noDeonticModule, noTraceForOtherFunctions, requireTrace, runDeonticLimited, traceFromJSON)
import qualified L4.StateGraph as StateGraph
import qualified L4.StateGraph.Dot as StateGraph
import qualified LSP.L4.Viz.VizExpr as VizExpr
import EvalLimits (limitHitMessage)
import qualified EvalLimits
import Ledger (InstanceRoutes, instanceRoutesHandler)
import Logging (logError, logInfo)
import Options (Options (..))
import Shared (jsonError, findRefused, refusedExportReason, trySynchronous)
import Types

import qualified Data.Aeson as Aeson
import Data.Aeson ((.=))
import qualified Data.ByteString.Char8 as BS8
import qualified Data.ByteString.Lazy as LBS
import Data.Int (Int64)
import Control.Concurrent.Async (forConcurrently)
import Control.Concurrent.QSem (newQSem, signalQSem, waitQSem)
import Control.DeepSeq (NFData)
import Control.Concurrent.STM (atomically, modifyTVar', readTVarIO)
import Control.Exception (bracket_, displayException, evaluate)
import Control.Monad (when)
import Control.Monad.IO.Class (liftIO)
import Control.Monad.Trans.Except (runExceptT)
import Data.Functor ((<&>))
import Control.Monad.Trans.Reader (runReaderT, asks, ask)
import Data.List (find)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import qualified Data.Maybe as Maybe
import Data.Scientific (Scientific)
import qualified Data.Set as Set
import Data.Text (Text)
import Servant
import System.Timeout (timeout)

-- | The data plane API — per-deployment function evaluation.
type DataPlaneApi =
  "deployments" :> Capture "deploymentId" Text :> DeploymentRoutes

-- | Short routes: /{id} and /{id}/{fn}/... as aliases for the full paths.
-- These MUST appear after HealthApi, ControlPlaneApi, and DataPlaneApi in ServiceApi
-- so that literal prefixes like "health" and "deployments" match first.
type ShortRoutes =
  Capture "deploymentId" Text :> ShortDeploymentRoutes

type ShortDeploymentRoutes =
       -- GET /{id} → deployment status
       QueryParam "functions" Text :> Get '[JSON] DeploymentStatusResponse
       -- PUT /{id} → replace deployment
  :<|> MultipartForm Mem (MultipartData Mem) :> Verb 'PUT 202 '[JSON] DeploymentStatusResponse
       -- DELETE /{id} → remove deployment
  :<|> DeleteNoContent
       -- GET /{id}/functions → list functions
  :<|> "functions" :> Get '[JSON] [SimpleFunction]
       -- GET /{id}/openapi.json → OpenAPI spec
  :<|> "openapi.json" :> Get '[JSON] Aeson.Value
       -- GET /{id}/files → file browsing
  :<|> ShortFileBrowseApi
       -- /{id}/{fn}/... → function routes
  :<|> Capture "name" Text :> FunctionRoutes

type DeploymentRoutes =
       "functions" :> Get '[JSON] [SimpleFunction]
  :<|> "functions" :> Capture "name" Text :> FunctionRoutes
  :<|> "openapi.json" :> Get '[JSON] Aeson.Value
       -- /deployments/{id}/instances/... → the instance ledger ("Ledger");
       -- long routes only, since a short /{id}/instances is a function name
  :<|> InstanceRoutes

-- | Evaluation responses include an X-Eval-Alloc-Bytes header reporting
-- the GHC allocation bytes consumed by the evaluation.
type EvalResponse a = Headers '[Header "X-Eval-Alloc-Bytes" Int64] a

type FunctionRoutes =
       Get '[JSON] AnnotatedFunctionSummary
  :<|> "evaluation" :> Header "X-L4-Trace" Text :> QueryParam "trace" TraceLevel :> QueryParam "graphviz" Bool :> ReqBody '[JSON] FnArguments :> Post '[JSON] (EvalResponse SimpleResponse)
  :<|> "evaluation" :> "batch" :> Header "X-L4-Trace" Text :> QueryParam "trace" TraceLevel :> QueryParam "graphviz" Bool :> ReqBody '[JSON] BatchRequest :> Post '[JSON] (EvalResponse BatchResponse)
  :<|> "query-plan" :> ReqBody '[JSON] FnArguments :> Post '[JSON] QueryPlanResponse
       -- GET .../ladder → the same RenderAsLadderInfo that query-plan already
       -- returns in its "ladder" field, on its own, without posting arguments.
  :<|> "ladder" :> Get '[JSON] VizExpr.RenderAsLadderInfo
  :<|> "state-graphs" :> Get '[JSON] StateGraphListResponse
  :<|> "state-graphs" :> Capture "graphName" Text :> Get '[PlainText] Text

-- | Combined handler.
dataPlaneHandler :: Visibility -> ServerT DataPlaneApi AppM
dataPlaneHandler vis deployIdText =
       listFunctionsHandler deployId
  :<|> functionRoutesHandler vis deployId
  :<|> openApiHandler vis deployId
  :<|> instanceRoutesHandler deployIdText
 where
  deployId = DeploymentId deployIdText

-- | Handler for short routes: /{id}/...
shortRoutesHandler :: Visibility -> ServerT ShortRoutes AppM
shortRoutesHandler vis deployIdText =
       getDeploymentHandler vis deployIdText
  :<|> putDeploymentHandler deployIdText
  :<|> deleteDeploymentHandler deployIdText
  :<|> listFunctionsHandler deployId
  :<|> openApiHandler vis deployId
  :<|> shortFileBrowseHandler deployId
  :<|> functionRoutesHandler vis deployId
 where
  deployId = DeploymentId deployIdText

functionRoutesHandler :: Visibility -> DeploymentId -> Text -> ServerT FunctionRoutes AppM
functionRoutesHandler vis deployId fnName =
       getFunctionHandler vis deployId fnName
  :<|> evalFunctionHandler vis deployId fnName
  :<|> batchFunctionHandler vis deployId fnName
  :<|> queryPlanHandler' vis deployId fnName
  :<|> ladderHandler vis deployId fnName
  :<|> listStateGraphsHandler vis deployId fnName
  :<|> getStateGraphDotHandler vis deployId fnName

-- ----------------------------------------------------------------------------
-- Deployment lookup helpers
-- ----------------------------------------------------------------------------

-- | Require a deployment to be in Ready state.
-- Uses optimistic compilation: if the deployment is Pending or Compiling,
-- waits up to 2 seconds for compilation to finish. If it finishes in time,
-- returns the result. Otherwise returns HTTP 202 with a "compiling" response.
requireDeploymentReady :: DeploymentId -> AppM (Map Text ValidatedFunction, DeploymentMetadata)
requireDeploymentReady deployId = do
  debugMode <- asks (.options.debug)
  -- First check if the deployment exists at all
  registry <- asks (.deploymentRegistry) >>= liftIO . readTVarIO
  case Map.lookup deployId registry of
    Nothing -> throwError err404
    _ -> pure ()

  result <- tryCompileWithTimeout deployId 2_000_000
  case result of
    CompilationReady fns meta -> pure (fns, meta)
    CompilationInProgress ->
      throwError ServerError
        { errHTTPCode = 202
        , errReasonPhrase = "Accepted"
        , errBody = Aeson.encode $ Aeson.object
            [ "status" .= ("compiling" :: Text)
            , "retryAfterMs" .= (2000 :: Int)
            ]
        , errHeaders = [("Retry-After", "2")]
        }
    CompilationError err ->
      if debugMode
        then throwError err500 { errBody = jsonError ("Deployment compilation failed: " <> err) }
        else throwError err500 { errBody = jsonError "Deployment compilation failed" }

-- | Look up a function by name within a deployment.
-- Tries the exact name first, then falls back to matching by sanitized name
-- (so that "check-person" in a URL matches the function "check person").
--
-- A name that the deployment left out because its @export is refused
-- ('metaRefusedExports') is not found either, and the 404 says why, matched
-- the same way ('findRefused'), when the caller may see functions.
requireFunction :: Visibility -> DeploymentMetadata -> Map Text ValidatedFunction -> Text -> AppM ValidatedFunction
requireFunction vis meta fns fnName =
  case Map.lookup fnName fns of
    Just vf -> pure vf
    Nothing ->
      -- Fall back: find a function whose name sanitizes to the same form
      let sanitized = sanitizePropertyName fnName
          match = find (\(k, _) -> sanitizePropertyName k == sanitized) (Map.toList fns)
      in case (match, findRefused vis meta fnName) of
        (Just (_, vf), _) -> pure vf
        (Nothing, Just r) -> throwError err404 { errBody = jsonError (refusedExportMessage r) }
        (Nothing, Nothing) -> throwError err404 { errBody = jsonError "Function not found" }

-- | What a call to an @export that the deploy left out is told.
refusedExportMessage :: RefusedExport -> Text
refusedExportMessage r = "Function not found: " <> refusedExportReason r

-- ----------------------------------------------------------------------------
-- Handlers
-- ----------------------------------------------------------------------------

-- | GET /deployments/{id}/functions
listFunctionsHandler :: DeploymentId -> AppM [SimpleFunction]
listFunctionsHandler deployId = do
  logger <- asks (.logger)
  liftIO $ logInfo logger "Functions listed"
    [("deploymentId", Aeson.toJSON deployId.unDeploymentId)]
  (fns, _meta) <- requireDeploymentReady deployId
  pure [SimpleFunction fn.fnImpl.name fn.fnImpl.description | fn <- Map.elems fns]

-- | GET /deployments/{id}/functions/{fn}
getFunctionHandler :: Visibility -> DeploymentId -> Text -> AppM AnnotatedFunctionSummary
getFunctionHandler vis deployId fnName = do
  logger <- asks (.logger)
  liftIO $ logInfo logger "Function retrieved"
    [ ("deploymentId", Aeson.toJSON deployId.unDeploymentId)
    , ("functionName", Aeson.toJSON fnName)
    ]
  (fns, meta) <- requireDeploymentReady deployId
  vf <- requireFunction vis meta fns fnName
  let fn = vf.fnImpl
  -- Find the source file from metadata
  let sourceFile = case [fs.fsSourceFile | fs <- meta.metaFunctions, fs.fsName == fn.name] of
        (sf:_) -> sf
        [] -> Nothing
  pure $ AnnotatedFunctionSummary FunctionSummary
    { fsName = fn.name
    , fsDescription = fn.description
    , fsParameters = fn.parameters
    , fsReturnType = fn.returnType
    , fsReturnSchema = fn.returnSchema
    , fsSection = Nothing
    , fsIsDeontic = fn.isDeontic
    , fsSourceFile = sourceFile
    }

-- | POST /deployments/{id}/functions/{fn}/evaluation
evalFunctionHandler
  :: Visibility
  -> DeploymentId
  -> Text
  -> Maybe Text       -- X-L4-Trace header
  -> Maybe TraceLevel -- ?trace= query param
  -> Maybe Bool       -- ?graphviz= query param
  -> FnArguments
  -> AppM (EvalResponse SimpleResponse)
evalFunctionHandler vis deployId fnName mTraceHeader mTraceParam mGraphViz fnArgs = do
  logger <- asks (.logger)
  liftIO $ logInfo logger "Function evaluated"
    [ ("deploymentId", Aeson.toJSON deployId.unDeploymentId)
    , ("functionName", Aeson.toJSON fnName)
    ]
  (fns, meta) <- requireDeploymentReady deployId
  vf <- requireFunction vis meta fns fnName

  -- Does this function return a DEONTIC? (its type, not its parameters' names)
  let isDeontic = isDeonticFunction vf

  -- Build reverse mapping so REST API accepts both hyphenated and spaced field names
  let reverseMap = buildPropertyReverseMap vf.fnImpl.parameters
      rawArgs = Map.toList fnArgs.fnArguments
      remappedArgs = remapArguments reverseMap rawArgs
      presumption = Maybe.fromMaybe PresumeSoft fnArgs.presumption

  (result, allocBytes) <- case (isDeontic, fnArgs.startTime, fnArgs.events) of
    -- Non-deontic function: reject deontic params
    (False, Just _, _) ->
      throwError err400 { errBody = jsonError noTraceForOtherFunctions }
    (False, _, Just _) ->
      throwError err400 { errBody = jsonError noTraceForOtherFunctions }
    -- Non-deontic function: existing path
    (False, Nothing, Nothing) ->
      runEvaluatorFor vf fnArgs.fnEvalBackend remappedArgs Nothing mTraceHeader mTraceParam mGraphViz presumption
    -- Deontic function: require both startTime and events, then replay them
    (True, mStart, mEvents) -> case requireTrace mStart mEvents of
      Left msg -> throwError err400 { errBody = jsonError msg }
      Right (st, evts) ->
        runDeonticEvaluatorFor vf remappedArgs st evts
          mTraceHeader mTraceParam mGraphViz presumption
  case result of
    SimpleError _ -> throwEvalError allocBytes result
    _ -> pure $ addHeader allocBytes result

-- | POST /deployments/{id}/functions/{fn}/evaluation/batch
batchFunctionHandler
  :: Visibility
  -> DeploymentId
  -> Text
  -> Maybe Text       -- X-L4-Trace header
  -> Maybe TraceLevel -- ?trace= query param
  -> Maybe Bool       -- ?graphviz= query param
  -> BatchRequest
  -> AppM (EvalResponse BatchResponse)
batchFunctionHandler vis deployId fnName mTraceHeader mTraceParam mGraphViz batchArgs = do
  logger <- asks (.logger)
  liftIO $ logInfo logger "Batch evaluated"
    [ ("deploymentId", Aeson.toJSON deployId.unDeploymentId)
    , ("functionName", Aeson.toJSON fnName)
    ]
  let traceLevel = determineTraceLevel mTraceHeader mTraceParam
      includeGraphViz = traceLevel == TraceFull && Maybe.fromMaybe False mGraphViz
  (fns, meta) <- requireDeploymentReady deployId
  vf <- requireFunction vis meta fns fnName

  -- Capture the environment before going concurrent
  env <- ask

  -- Build reverse mapping so REST API accepts both hyphenated and spaced field names
  let reverseMap = buildPropertyReverseMap vf.fnImpl.parameters

  -- Evaluate the cases concurrently, but each case only once it holds one of
  -- the process's batch slots ('batchSlots', one per capability, shared with
  -- every other batch in flight), collecting alloc bytes per case.
  --
  -- A case's time limit is wall-clock, so it counts whatever shares the core
  -- while the case runs. With every case started at once, each case's timer
  -- counted its siblings' work as well as its own: on one core, forty cases of
  -- a fifth of a second each failed the batch under a three-second limit that
  -- no case came near (TRAFFICJAM, 2026-10-02). A case acquires its slot
  -- before 'withEvalLimits' starts its clock, so waiting for a slot is not
  -- counted either.
  --
  -- A case that hits a limit is an errored case (below), marked with the
  -- limit it hit: it does not take the other cases' answers down with it.
  let limitHitCase (hit, allocBytes) =
        (SimpleError (EvaluatorLimited hit (limitHitMessage env.options hit)), allocBytes)

  -- In front of the shared slots, each request has a bound of its own, as
  -- many units as there are shared slots, so that a request never has more
  -- than that many cases waiting for a shared slot. Without it, every case of
  -- a big batch queued at once, and a one-case batch from another client sent
  -- 0.5 s later waited for the whole big batch: 11.5 s, against 0.1 s before
  -- the slots were shared (-N2, 12 slow cases, 2026-10-03). This depends on
  -- base's QSem granting a released unit to the oldest waiter ("guaranteed
  -- FIFO ordering for satisfying blocked waitQSem calls"): the small batch's
  -- case is then next in line. Do not swap in an STM TSem, which wakes every
  -- waiter and lets any of them take the unit, so a big batch can keep it.
  local <- liftIO $ newQSem env.batchSlots.count
  evalResults <- liftIO $ forConcurrently batchArgs.cases $ \inputCase ->
    bracket_ (waitQSem local) (signalQSem local) $
    bracket_ (waitQSem env.batchSlots.shared) (signalQSem env.batchSlots.shared) do
      let presumption' = Maybe.fromMaybe PresumeSoft batchArgs.presumption
          -- a startTime or events that is not an input is not passed on: a
          -- non-null one is refused below, and a null one is a field left out
          args = remapArguments reverseMap
            [ (k, Just v)
            | (k, v) <- Map.toList inputCase.attributes
            , not (isStrayTraceField vf.fnImpl.parameters k) ]
      -- An exception the case raises by itself is that case's error. It must not
      -- escape 'forConcurrently', which would fail the whole batch.
      r <- trySynchronous $ runAppM env $
        if isDeonticFunction vf
          then runDeonticBatchCase vf reverseMap inputCase.attributes traceLevel includeGraphViz presumption'
          else case strayTraceOfCase vf inputCase.attributes of
            Just refusal -> pure $ Right (SimpleError (InterpreterError refusal), 0)
            Nothing -> runEvaluatorForDirectLimited False vf Nothing args outputFilter traceLevel includeGraphViz presumption'
      case r of
        Left e -> do
          logError env.logger "Batch case raised an exception"
            [ ("deploymentId", Aeson.toJSON deployId.unDeploymentId)
            , ("functionName", Aeson.toJSON fnName)
            , ("error", Aeson.toJSON (displayException e)) ]
          pure (inputCase.id, Right (SimpleError (InterpreterError batchCaseFailed), 0))
        Right done -> pure (inputCase.id, either limitHitCase id <$> done)

  -- Check for fatal errors and propagate. None is a case's own: the one left
  -- is a function with no evaluator for its backend, which fails every case.
  case [err | (_, Left err) <- evalResults] of
    (err:_) -> throwError err
    [] -> pure ()

  let
    responses = [(rid, simpleResp, alloc) | (rid, Right (simpleResp, alloc)) <- evalResults]
    nCases = length responses
    totalAllocBytes = sum [alloc | (_, _, alloc) <- responses]

    -- Every case comes back. An answer carries its result; a refusal is a
    -- determinate answer too, and carries its reason and the defaults it
    -- rests on (T6); an error carries its message, so that no case vanishes
    -- into the count without a reason, and an error that is a limit hit says
    -- which limit, so a client can tell it from one that will recur. Only
    -- answers and refusals count as processed.
    outputCase (rid, simpleRes, _) = case simpleRes of
      SimpleResponse r -> OutputCase
        { id = rid, attributes = r.fnResult, graphviz = r.graphviz
        , presumed = r.presumed, outcome = CaseAnswered }
      SimpleError (EvaluatorRefused reason presumedInputs) -> OutputCase
        { id = rid, attributes = Map.empty, graphviz = Nothing
        , presumed = presumedInputs, outcome = CaseRefused reason }
      SimpleError (EvaluatorLimited hit msg) -> OutputCase
        { id = rid, attributes = Map.empty, graphviz = Nothing
        , presumed = [], outcome = CaseLimited hit msg }
      SimpleError err -> OutputCase
        { id = rid, attributes = Map.empty, graphviz = Nothing
        , presumed = [], outcome = CaseErrored (prettyEvaluatorError err) }
    outputCases = map outputCase responses

    nSuccessful = length [ () | c <- outputCases, not (isErrored c.outcome) ]
    nIgnored = nCases - nSuccessful
    isErrored = \case
      CaseErrored _   -> True
      CaseLimited _ _ -> True
      _               -> False

  pure $ addHeader totalAllocBytes $ BatchResponse
    { cases = outputCases
    , summary = OutputSummary
        { casesRead = nCases
        , casesProcessed = nSuccessful
        , casesIgnored = nIgnored
        , processorDurationSec = 0
        , casesPerSec = 0
        , processorQueuedSec = 0
        }
    }
 where
  outputFilter = if Set.null outputFilter' then Nothing else Just outputFilter'
  outputFilter' =
    Set.fromList $
      Maybe.mapMaybe
        ( \case
            OutcomeAttribute t -> Just t
            OutcomePropertyObject _ -> Nothing
        )
        batchArgs.outcomes

-- | POST /deployments/{id}/functions/{fn}/query-plan
--
-- The plan is computed here, under --eval-timeout. Returned unevaluated, it
-- would be computed while Warp sends the response, and by then Warp's own
-- connection timeout (30 s) is running again: a plan that took longer was cut
-- off at 30 to 60 s, the connection closed with no status and no error.
queryPlanHandler' :: Visibility -> DeploymentId -> Text -> FnArguments -> AppM QueryPlanResponse
queryPlanHandler' vis deployId fnName fnArgs = do
  logger <- asks (.logger)
  liftIO $ logInfo logger "Query plan generated"
    [ ("deploymentId", Aeson.toJSON deployId.unDeploymentId)
    , ("functionName", Aeson.toJSON fnName)
    ]
  (fns, meta) <- requireDeploymentReady deployId
  vf <- requireFunction vis meta fns fnName
  cached <- requireDecisionQueryCache deployId fnName vf
  withinEvalTimeout $ do
    let plan = queryPlan fnName cached fnArgs
    -- Encoding computes all of the plan that is sent.
    _ <- evaluate (LBS.length (Aeson.encode plan))
    pure plan

-- | GET /deployments/{id}/functions/{fn}/ladder
--
-- Returns the ladder-diagram IR for a boolean @DECIDE@.
--
-- This is deliberately NOT a new information surface: the byte-identical value
-- is already returned in the @ladder@ field of every 200 from
-- @POST .../query-plan@ (see 'Backend.DecisionQueryPlan.queryPlan', which sets
-- @ladder = Just cached.ladderInfo@ unconditionally). The GET exists so a
-- client that wants only the decision structure can fetch it without posting an
-- argument set and discarding the plan — and so that structure is cacheable and
-- linkable. Both handlers read the same memoised 'CachedDecisionQuery', so
-- there is exactly one ladder per function however it is reached.
--
-- Inherited limits, same as query-plan: only @\@export@ed functions are in the
-- registry, and only boolean-returning DECIDEs visualize (anything else is the
-- 400 raised by 'buildDecisionQueryCacheFromCompiled').
--
-- Ladder leaves and query-plan atoms are in ONE @atomId@ namespace: every atomId
-- the plan reports is on the diagram, and IS accepted as a binding key by
-- @query-plan@. That is the whole point of the route: fetch the diagram once,
-- then post answers keyed by what the diagram calls them.
--
-- The containment runs one way, and only one way. Every plan atom is a ladder
-- leaf; NOT every ladder leaf is a plan atom. The standing exception is the
-- boolean arguments of an @App@ — 'vizExprToBoolExpr' compiles the application to
-- one BDD variable and does not descend, so its arguments are drawn but are not
-- atoms, have no @impactByAtomId@ entry, and binding one does nothing. Unchanged
-- by this fix in substance; changed only in that such a leaf now keeps a UUID
-- rather than being rewritten to a bare decimal indistinguishable from a @unique@
-- binding key. @QueryPlanSpec@'s @atom identity, across shapes@ group pins both
-- the containment and the exception, over seven shapes including record
-- projections, WHERE-expansion and the IMPLIES seam.
--
-- It was not always so — see upstream smucclaw/l4-ide#935. Both ids were once
-- UUID5 over @"fn|label|refs=..."@, but the ladder rendered each ref as its
-- numeric @rootUnique@ over the atom's /direct/ ref set while
-- @L4.Decision.QueryPlan.atomIdByUnique@ rendered it as the ref's /label/ over
-- the /transitive closure/, so they disagreed for every atom with a non-empty
-- ref set — which is every ordinary leaf — and a binding keyed by a ladder
-- atomId was accepted with a 200 and did nothing at all. Since R3
-- (WHERE-INLINING-SPEC §10.1, smucclaw/l4-ide#1013) both are the hash of the
-- leaf's C1 term key, which the ladder records once while drawing and the plan
-- reads ("L4.Viz.AtomKey"), so they agree by construction; what is left of the
-- reconciliation in 'buildDecisionQueryCacheFromCompiled' only names them under
-- the function name this deployment serves. 'IntegrationSpec' pins it, including
-- the end-to-end claim that such a binding moves @determined@.
ladderHandler :: Visibility -> DeploymentId -> Text -> AppM VizExpr.RenderAsLadderInfo
ladderHandler vis deployId fnName = do
  logger <- asks (.logger)
  liftIO $ logInfo logger "Ladder retrieved"
    [ ("deploymentId", Aeson.toJSON deployId.unDeploymentId)
    , ("functionName", Aeson.toJSON fnName)
    ]
  (fns, meta) <- requireDeploymentReady deployId
  vf <- requireFunction vis meta fns fnName
  cached <- requireDecisionQueryCache deployId fnName vf
  pure cached.ladderInfo

-- | Fetch a function's memoised decision-query cache, building and storing it
-- on first use. Shared by 'queryPlanHandler'' and 'ladderHandler' so that the
-- ladder a client sees is the same object either way, and so that whichever
-- endpoint is hit first pays the (one-time) visualization + BDD cost.
--
-- Two different things need bounding here, and they need two different bounds:
--
--   * the SIZE of what gets serialized, by 'Options.Options.maxLadderNodes'.
--     A ladder is drawn in AND\/OR normal form, and reaching that form
--     distributes OR over AND, so @(a AND b) OR (c AND d) OR …@ over 2n
--     variables becomes 2^n clauses. Sixteen variables serialize to 366 KB,
--     thirty-two to tens of megabytes streamed over minutes. No timeout bounds
--     that: the cost is in writing the answer out, and it is paid on every
--     request, not just the first.
--
--   * the TIME to build it, by @evalTimeout@. The node budget cannot do this
--     job, because by the time it can be consulted the structure it is
--     measuring already exists: 'LadderViz.doVisualize' materialises the whole
--     normal form eagerly. Measured, 32 variables take ~0.5s to build and 64
--     do not finish at all — so on an unauthenticated GET, without this, a
--     four-line L4 file pins a request thread and one of the
--     'Options.Options.maxConcurrentRequests' slots indefinitely.
--
-- The 'evaluate' is what makes the timeout bite: 'buildDecisionQueryCacheFromCompiled'
-- is pure, so without forcing it the timeout would wrap a thunk and expire
-- around nothing. WHNF is enough here only because of what is strict downstream:
-- 'LadderViz.doVisualize' is matched on (which is the expensive part, and is
-- eager — this is what the 64-variable case in 'IntegrationSpec' actually trips
-- on), 'exceedsNodeBudget' is a 'when' guard, and every field of
-- 'CachedDecisionQuery' — including @core@, hence the BDD — carries a bang, so
-- the constructor cannot be returned without entering each.
--
-- What that does NOT cover is serialization: Servant encodes the response after
-- this returns, outside the timeout. That holds for 'ladderHandler';
-- 'queryPlanHandler'' encodes its plan itself, under the timeout. It is not an
-- oversight, it is why the node budget exists and why it is a separate limit. Removing the budget and
-- leaving only this timeout was measured: the 32-variable case then passes the
-- timeout in well under a second and the request still does not complete.
requireDecisionQueryCache :: DeploymentId -> Text -> ValidatedFunction -> AppM CachedDecisionQuery
requireDecisionQueryCache deployId fnName vf =
  case vf.fnDecisionQueryCache of
    Just c -> pure c
    Nothing -> do
      compiled <- case vf.fnCompiled of
        Nothing -> throwError err500 { errBody = jsonError "No compiled module available for query-plan" }
        Just c -> pure c
      opts <- asks (.options)
      let attempt :: Either ServerError CachedDecisionQuery
          attempt =
            buildDecisionQueryCacheFromCompiled
              opts.maxLadderNodes fnName compiled vf.fnSourceText
      settled <- liftIO $ timeout (opts.evalTimeout * 1_000_000) (evaluate attempt)
      c <- case settled of
        Nothing -> throwError err500
          { errBody = jsonError
              "Building the decision structure for this function exceeded the evaluation timeout" }
        Just (Left e) -> throwError e
        Just (Right c) -> pure c
      storeDecisionQueryCache deployId fnName c
      pure c

-- | Persist a freshly-built decision query cache back into the deployment registry
-- so subsequent requests can reuse it without rebuilding.
storeDecisionQueryCache :: DeploymentId -> Text -> CachedDecisionQuery -> AppM ()
storeDecisionQueryCache deployId fnName cache = do
  registryTVar <- asks (.deploymentRegistry)
  liftIO $ atomically $ modifyTVar' registryTVar $ \registry ->
    case Map.lookup deployId registry of
      Just (DeploymentReady fns meta) ->
        case Map.lookup fnName fns of
          Just vf ->
            let vf' = vf { fnDecisionQueryCache = Just cache }
            in Map.insert deployId (DeploymentReady (Map.insert fnName vf' fns) meta) registry
          Nothing -> registry
      _ -> registry

-- ----------------------------------------------------------------------------
-- State Graph Handlers
-- ----------------------------------------------------------------------------

-- | GET /deployments/{id}/functions/{fn}/state-graphs
listStateGraphsHandler :: Visibility -> DeploymentId -> Text -> AppM StateGraphListResponse
listStateGraphsHandler vis deployId fnName = do
  logger <- asks (.logger)
  liftIO $ logInfo logger "State graphs listed"
    [ ("deploymentId", Aeson.toJSON deployId.unDeploymentId)
    , ("functionName", Aeson.toJSON fnName)
    ]
  (fns, meta) <- requireDeploymentReady deployId
  vf <- requireFunction vis meta fns fnName
  case vf.fnCompiled of
    Nothing -> throwError err404 { errBody = jsonError "No compiled module found for function" }
    Just compiled -> do
      let graphs = StateGraph.extractStateGraphs compiled.compiledModule
      pure $ StateGraphListResponse
        { graphs = map (\sg -> StateGraphInfo sg.sgName Nothing) graphs
        }

-- | GET /deployments/{id}/functions/{fn}/state-graphs/{graphName}
getStateGraphDotHandler :: Visibility -> DeploymentId -> Text -> Text -> AppM Text
getStateGraphDotHandler vis deployId fnName graphName = do
  logger <- asks (.logger)
  liftIO $ logInfo logger "State graph retrieved"
    [ ("deploymentId", Aeson.toJSON deployId.unDeploymentId)
    , ("functionName", Aeson.toJSON fnName)
    , ("graphName", Aeson.toJSON graphName)
    ]
  (fns, meta) <- requireDeploymentReady deployId
  vf <- requireFunction vis meta fns fnName
  case vf.fnCompiled of
    Nothing -> throwError err404 { errBody = jsonError "No compiled module found for function" }
    Just compiled -> do
      let graphs = StateGraph.extractStateGraphs compiled.compiledModule
      case find (\sg -> sg.sgName == graphName) graphs of
        Nothing -> throwError err404 { errBody = jsonError "State graph not found" }
        Just graph -> do
          let opts = StateGraph.defaultStateGraphOptions
          pure $ StateGraph.stateGraphToDot opts graph

-- | GET /deployments/{id}/openapi.json
-- Serves from in-memory registry if ready, or from disk cache if pending/compiling.
-- Never triggers compilation — only evaluation endpoints should do that.
openApiHandler :: Visibility -> DeploymentId -> AppM Aeson.Value
openApiHandler vis deployId = do
  logger <- asks (.logger)
  serverName <- asks (.serverName)
  liftIO $ logInfo logger "OpenAPI spec retrieved"
    [("deploymentId", Aeson.toJSON deployId.unDeploymentId)]
  registry <- asks (.deploymentRegistry) >>= liftIO . readTVarIO
  meta <- case Map.lookup deployId registry of
    Just (DeploymentReady _fns meta) -> pure meta
    Just (DeploymentPending _) -> serveCachedOrFail deployId
    Just DeploymentCompiling -> serveCachedOrFail deployId
    Just (DeploymentFailed _) -> serveCachedOrFail deployId
    Nothing -> throwError err404
  pure $ buildOpenApiDoc serverName vis [(deployId.unDeploymentId, meta)]
 where
  serveCachedOrFail did = do
    cached <- tryLoadCachedMeta did
    case cached of
      Just meta -> pure meta
      Nothing -> throwError err503 { errBody = jsonError "Deployment is pending and no cached metadata available" }
  tryLoadCachedMeta did = do
    store <- asks (.bundleStore)
    mBytes <- liftIO $ BundleStore.loadMetadataCache store did.unDeploymentId
    case mBytes of
      Nothing -> pure Nothing
      Just bytes -> case Aeson.eitherDecode bytes of
        Left _ -> pure Nothing
        Right meta -> pure (Just meta)

-- ----------------------------------------------------------------------------
-- Evaluation helpers
-- ----------------------------------------------------------------------------

-- | Run a function evaluator, returning SimpleResponse and alloc bytes.
runEvaluatorFor
  :: ValidatedFunction
  -> Maybe EvalBackend
  -> [(Text, Maybe FnLiteral)]
  -> Maybe (Set.Set Text)
  -> Maybe Text       -- X-L4-Trace header
  -> Maybe TraceLevel -- ?trace= query param
  -> Maybe Bool       -- ?graphviz= query param
  -> Presumption
  -> AppM (SimpleResponse, Int64)
runEvaluatorFor vf engine args outputFilter mTraceHeader mTraceParam mGraphViz presumption = do
  let traceLevel = determineTraceLevel mTraceHeader mTraceParam
      includeGraphViz = traceLevel == TraceFull && Maybe.fromMaybe False mGraphViz
  runEvaluatorForDirect vf engine args outputFilter traceLevel includeGraphViz presumption

-- | Core evaluator logic. Returns the response and GHC allocation bytes consumed.
runEvaluatorForDirect
  :: ValidatedFunction
  -> Maybe EvalBackend
  -> [(Text, Maybe FnLiteral)]
  -> Maybe (Set.Set Text)
  -> TraceLevel
  -> Bool
  -> Presumption
  -> AppM (SimpleResponse, Int64)
runEvaluatorForDirect vf engine args outputFilter traceLevel includeGraphViz presumption =
  runEvaluatorForDirectLimited True vf engine args outputFilter traceLevel includeGraphViz presumption
    >>= either (const resourceLimitExceeded) pure

-- | 'runEvaluatorForDirect', returning a limit hit (and the bytes allocated up
-- to it) instead of failing the request, so that the batch endpoint can report
-- it on the one case that hit it.
--
-- The first argument says whether the caller writes the reasoning tree. A
-- batch does not (it reads the result, the GraphViz text and what the answer
-- presumed), so it drops the tree before the limits force the response:
-- otherwise a traced batch would pay for a tree it never sends.
runEvaluatorForDirectLimited
  :: Bool
  -> ValidatedFunction
  -> Maybe EvalBackend
  -> [(Text, Maybe FnLiteral)]
  -> Maybe (Set.Set Text)
  -> TraceLevel
  -> Bool
  -> Presumption
  -> AppM (Either (LimitHit, Int64) (SimpleResponse, Int64))
runEvaluatorForDirectLimited keepReasoning vf engine args outputFilter traceLevel includeGraphViz presumption = do
  let evalBackend = Maybe.fromMaybe JL4 engine
  case Map.lookup evalBackend vf.fnEvaluator of
    Nothing -> throwError err500 { errBody = jsonError "No evaluator available for backend" }
    Just runFn -> do
      limited <-
        withEvalLimits $
          fmap (fmap (\r -> if keepReasoning then r else r { reasoning = emptyReasoning })) $
            runExceptT
              ( runFn.runFunction
                  args
                  outputFilter
                  traceLevel
                  includeGraphViz
                  presumption
              )
      pure $ limited <&> \(evaluationResult, allocBytes) -> case evaluationResult of
        Left err -> (SimpleError err, allocBytes)
        Right r -> (SimpleResponse r, allocBytes)

-- | Run deontic evaluation with EVALTRACE: @/evaluation@'s half of the shared
-- path ('runDeonticLimited'), which reports a limit hit as a 500.
runDeonticEvaluatorFor
  :: ValidatedFunction
  -> [(Text, Maybe FnLiteral)]
  -> Scientific       -- ^ Start time
  -> [TraceEvent]     -- ^ Events
  -> Maybe Text       -- X-L4-Trace header
  -> Maybe TraceLevel -- ?trace= query param
  -> Maybe Bool       -- ?graphviz= query param
  -> Presumption
  -> AppM (SimpleResponse, Int64)
runDeonticEvaluatorFor vf args startTime events mTraceHeader mTraceParam mGraphViz presumption = do
  let traceLevel = determineTraceLevel mTraceHeader mTraceParam
      includeGraphViz = traceLevel == TraceFull && Maybe.fromMaybe False mGraphViz

  when (Maybe.isNothing vf.fnCompiled) $
    throwError err500 { errBody = jsonError noDeonticModule }

  cfg <- asks (.options)
  limited <- liftIO $ runDeonticLimited cfg vf args startTime events traceLevel includeGraphViz presumption True
  case limited of
    Left _ -> resourceLimitExceeded
    Right (Left err, allocBytes) -> pure (SimpleError err, allocBytes)
    Right (Right r, allocBytes) -> pure (SimpleResponse r, allocBytes)

-- | One case of a batch for a DEONTIC function: the case carries its own
-- @startTime@ and @events@ among its attributes, and the rest are the inputs.
-- A case without them is an errored case, with the refusal @/evaluation@ gives.
--
-- The trace is read from the attributes as the case arrived, before the inputs'
-- names are mapped back to the rule's: @/evaluation@ does not map the events'
-- names either, so a party that is a record reads the same in both.
-- Like any batch case, it does not write the reasoning tree, and drops it before
-- the limits force the outcome ('runDeonticLimited').
runDeonticBatchCase
  :: ValidatedFunction
  -> Map Text Text
  -> Map Text FnLiteral
  -> TraceLevel
  -> Bool
  -> Presumption
  -> AppM (Either (LimitHit, Int64) (SimpleResponse, Int64))
runDeonticBatchCase vf reverseMap attributes traceLevel includeGraphViz presumption =
  case traceFromJSON (Aeson.toJSON <$> Map.lookup "startTime" attributes) (Aeson.toJSON <$> Map.lookup "events" attributes) of
    Left msg -> pure $ Right (SimpleError (InterpreterError msg), 0)
    Right (startTime, events) -> do
      cfg <- asks (.options)
      let inputs = remapArguments reverseMap
            [ (k, Just v) | (k, v) <- Map.toList attributes, k `notElem` ["startTime", "events"] ]
      limited <- liftIO $ runDeonticLimited cfg vf inputs startTime events traceLevel includeGraphViz presumption False
      pure $ limited <&> \(evaluationResult, allocBytes) -> case evaluationResult of
        Left err -> (SimpleError err, allocBytes)
        Right r -> (SimpleResponse r, allocBytes)

-- | What a batch case says when evaluating it raised an exception of its own.
-- The exception is in the service log; it is not the client's to read.
batchCaseFailed :: Text
batchCaseFailed = "This case could not be evaluated: the service failed on it. The other cases are answered."

-- | A batch case for a function that is not DEONTIC, with a trace among its
-- attributes: a @startTime@ or @events@ that is not one of the function's
-- inputs, and is not @null@. The case is an errored case with the refusal
-- @/evaluation@ gives for the same request, and the cases beside it are
-- answered. A function that declares inputs of those names reads them as inputs.
strayTraceOfCase :: ValidatedFunction -> Map Text FnLiteral -> Maybe Text
strayTraceOfCase vf attributes
  | or [ isStrayTraceField vf.fnImpl.parameters k && Aeson.toJSON v /= Aeson.Null
       | (k, v) <- Map.toList attributes ] = Just noTraceForOtherFunctions
  | otherwise = Nothing

-- | Run an AppM action in IO with a given environment.
runAppM :: AppEnv -> AppM a -> IO (Either ServerError a)
runAppM env action = runHandler $ runReaderT action env

resourceLimitExceeded :: AppM a
resourceLimitExceeded = throwError err500 { errBody = jsonError "Evaluation resource limit exceeded" }

-- | 'EvalLimits.withEvalLimits' under the service's configured limits.
withEvalLimits :: NFData b => IO b -> AppM (Either (LimitHit, Int64) (b, Int64))
withEvalLimits act = do
  cfg <- asks (.options)
  liftIO (EvalLimits.withEvalLimits cfg act)

-- | Run an action under --eval-timeout only. Unlike 'withEvalLimits' it sets no
-- allocation limit: that limit counts every byte allocated, not memory held,
-- and query plans have never been held to it.
withinEvalTimeout :: IO a -> AppM a
withinEvalTimeout act = do
  cfg <- asks (.options)
  result <- liftIO $ timeout (cfg.evalTimeout * 1_000_000) act
  case result of
    Nothing -> throwError err500 { errBody = jsonError "Query plan timed out" }
    Just x -> pure x

-- ----------------------------------------------------------------------------
-- Helpers
-- ----------------------------------------------------------------------------

-- | Throw a 422 Unprocessable Entity with the SimpleResponse JSON body
-- and the X-Eval-Alloc-Bytes header.
throwEvalError :: Int64 -> SimpleResponse -> AppM a
throwEvalError allocBytes resp =
  throwError ServerError
    { errHTTPCode = 422
    , errReasonPhrase = "Unprocessable Entity"
    , errBody = Aeson.encode resp
    , errHeaders =
        [ ("Content-Type", "application/json")
        , ("X-Eval-Alloc-Bytes", BS8.pack $ show allocBytes)
        ]
    }

-- | Determine trace level from header and query parameter.
determineTraceLevel :: Maybe Text -> Maybe TraceLevel -> TraceLevel
determineTraceLevel mHeader mParam =
  case mHeader of
    Just "full" -> TraceFull
    Just "none" -> TraceNone
    _ -> maybe TraceNone id mParam

