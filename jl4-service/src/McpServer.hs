{-# LANGUAGE DataKinds #-}
{-# LANGUAGE TypeOperators #-}

module McpServer (
  mcpHandler,
  -- * Tasks extension lifecycle
  reapExpiredTasks,
  -- * Constants (exported for discovery handlers / tests)
  supportedProtocolVersions,
  defaultProtocolVersion,
  tasksExtensionKey,
  -- * Tool names (exported for tests)
  buildToolNames,
) where

import qualified BundleStore
import DeploymentLoader (tryCompileWithTimeout, CompilationResult (..))
import EvalLimits (withEvalLimits)
import FileBrowser (searchIdentifier, searchTextWith, SearchMatch (..))
import SearchPattern (compilePatterns, identifierSyntax, invalidPatternNote, noMatchHint, patternSyntax)
import Logging (logInfo, logWarn)
import L4.FunctionSchema (Parameters (..))
import Shared (asciiName, nameCode, collectMetadataEntries, collectDeploymentMetadata, collectRefusedExports, findRefused, refusedExportReason, jsonError, sanitizeParameters, presumptionKey, presumptionSchema, presumptionCollision, inputSanitizedTo, buildPropertyReverseMap, remapFnLiteralKeys, sanitizeFieldNamesInText)
import Types

import Control.Monad (forM)
import Control.Monad.IO.Class (liftIO)
import Control.Monad.Trans.Reader (asks, ask)
import Control.Monad.Trans.Except (runExceptT)
import Control.Concurrent.Async (async, cancel)
import Control.Concurrent (threadDelay)
import Control.Concurrent.STM (atomically, modifyTVar', readTVar, readTVarIO, writeTVar, TVar)
import Data.Aeson ((.=))
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Types as Aeson.Types
import qualified Data.Aeson.Key as Aeson.Key
import qualified Data.Aeson.KeyMap as Aeson.KeyMap
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Data.Map.Strict (Map)
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Text.Encoding
import qualified Data.ByteString.Lazy as LBS
import qualified Data.Maybe as Maybe
import qualified Data.Set as Set
import Data.Int (Int64)
import Data.Time (UTCTime, getCurrentTime, diffUTCTime)
import qualified Data.UUID as UUID
import qualified Data.UUID.V4 as UUID
import Control.Exception (SomeException, catch)

import Backend.Api (EvalBackend (..), EvaluatorError (EvaluatorRefused), FnLiteral (..), LimitHit, Presumption (..), ResponseWithReason, RunFunction (..), TraceLevel (..))
import Options (Options (..))

-- ----------------------------------------------------------------------------
-- Protocol versions and extension identifiers
-- ----------------------------------------------------------------------------

-- | Protocol versions we accept on the wire, newest first. We negotiate
-- against this list when a client sends 'protocolVersion' in 'initialize'.
-- Keep oldest entries until we are ready to formally deprecate them per the
-- 2026-07-28 deprecation policy (12 months).
supportedProtocolVersions :: [Text]
supportedProtocolVersions =
  [ "2026-07-28"      -- final shipped name announced for the 2026 RC
  , "DRAFT-2026-v1"   -- in-flight draft constant from the spec repo
  , "2025-11-25"      -- previous GA
  , "2025-06-18"
  , "2025-03-26"      -- what jl4-service originally advertised
  ]

-- | What we advertise on the discovery endpoints when no client version
-- has been observed. Picking the latest is correct: clients that don't
-- know it MUST tolerate a higher number per spec.
defaultProtocolVersion :: Text
defaultProtocolVersion = "2026-07-28"

-- | Reverse-DNS identifier for the Tasks extension. Per the 2026-07-28
-- Extensions framework, all extensions are namespaced.
tasksExtensionKey :: Text
tasksExtensionKey = "io.modelcontextprotocol/tasks"

-- ----------------------------------------------------------------------------
-- Top-level handler
-- ----------------------------------------------------------------------------

-- | Handle an MCP JSON-RPC 2.0 request and return a JSON-RPC 2.0 response.
-- The first argument is an optional deployment scope (Nothing = org-wide).
-- Visibility controls which tools are advertised and callable.
--
-- This handler is fully stateless across requests: any two interleaved
-- calls observe identical state. Any per-conversation context (client info,
-- extension opt-ins) travels in '_meta' on every request.
mcpHandler :: Visibility -> Maybe Text -> Aeson.Value -> AppM Aeson.Value
mcpHandler vis mScope reqVal = do
  case parseJsonRpcRequest reqVal of
    Left errMsg ->
      pure $ jsonRpcError Nothing (-32700) errMsg
    Right (reqId, method, params) -> do
      logClientInfo params
      handleMethod vis mScope reqId method params

-- | Parse a JSON-RPC 2.0 request into (id, method, params).
parseJsonRpcRequest :: Aeson.Value -> Either Text (Maybe Aeson.Value, Text, Aeson.Value)
parseJsonRpcRequest val = case val of
  Aeson.Object obj -> do
    let mId = Aeson.KeyMap.lookup "id" obj
        mMethod = Aeson.KeyMap.lookup "method" obj
        params = Maybe.fromMaybe (Aeson.object []) (Aeson.KeyMap.lookup "params" obj)
    case mMethod of
      Just (Aeson.String method) -> Right (mId, method, params)
      _ -> Left "Missing or invalid 'method' field"
  _ -> Left "Request must be a JSON object"

-- ----------------------------------------------------------------------------
-- Method dispatch
-- ----------------------------------------------------------------------------

handleMethod :: Visibility -> Maybe Text -> Maybe Aeson.Value -> Text -> Aeson.Value -> AppM Aeson.Value
handleMethod _vis mScope reqId "initialize" params = do
  -- Initialize is informational under the 2026-07-28 stateless model: we
  -- echo what we support but do not record session-state. Old clients
  -- (2025-03-26 / 2025-11-25) still use this; new clients may skip it.
  let negotiated = negotiateProtocolVersion params
  mInstr <- case mScope of
    Just scope -> do
      env <- ask
      registry <- liftIO $ readTVarIO env.deploymentRegistry
      pure $ case Map.lookup (DeploymentId scope) registry of
        Just (DeploymentReady _ meta)        -> meta.metaDescription
        Just (DeploymentPending (Just meta)) -> meta.metaDescription
        _                                    -> Nothing
    Nothing -> pure Nothing
  pure $ jsonRpcResult reqId $ Aeson.object $
    [ "protocolVersion" .= negotiated
    , "serverInfo" .= Aeson.object
        [ "name" .= ("L4 Tools" :: Text)
        , "version" .= ("1.0.0" :: Text)
        ]
    , "capabilities" .= serverCapabilities
    ]
    <> maybe [] (\d -> ["instructions" .= d]) mInstr

handleMethod _vis _mScope reqId "notifications/initialized" _params =
  -- The notification is meaningless in the stateless model; we acknowledge
  -- it so old clients (2025-03-26) are happy.
  pure $ jsonRpcResult reqId (Aeson.object [])

handleMethod vis mScope reqId "tools/list" _params = do
  tools <- buildToolList vis mScope
  -- The exports the deploy left out are not tools. They are named, with why,
  -- under the result's @_meta@, which MCP leaves to the server; a client that
  -- does not read it sees the same list as before. They follow the
  -- visibility headers as the deployment status does ('visibleRefused').
  refused <- collectRefusedExports vis mScope
  pure $ jsonRpcResult reqId $ Aeson.object $
    [ "tools" .= tools ]
    <> [ "_meta" .= Aeson.object
           [ "l4/refusedExports" .=
               [ Aeson.object
                   ( [ "deployment" .= did
                     , "name" .= r.reName
                     ]
                     <> [ "file" .= r.reFile | not (Text.null r.reFile) ]
                     <> [ "reasons" .= r.reReasons ]
                     <> [ "nameServed" .= True | r.reNameServed ]
                   )
               | (did, r) <- refused
               ]
           ]
       | not (null refused)
       ]

handleMethod vis mScope reqId "tools/call" params = do
  case params of
    Aeson.Object obj -> do
      let mToolName = case Aeson.KeyMap.lookup "name" obj of
            Just (Aeson.String n) -> Just n
            _ -> Nothing
          mArguments = case Aeson.KeyMap.lookup "arguments" obj of
            Just v -> Just v
            _ -> Nothing
          tasksRequested = clientWantsTasks params
      case mToolName of
        Nothing ->
          pure $ jsonRpcError reqId (-32602) "Missing 'name' in params"
        Just toolName -> do
          callTool vis mScope reqId toolName tasksRequested
                   (misplacedPresumption obj)
                   (Maybe.fromMaybe (Aeson.object []) mArguments)
    _ ->
      pure $ jsonRpcError reqId (-32602) "Invalid params for tools/call"

-- 2026-07-28 Tasks extension methods. We accept these regardless of the
-- protocol-version the client claimed: a future client that advertises a
-- lower version but still wants tasks shouldn't get a -32601.
handleMethod _vis _mScope reqId "tasks/get" params =
  handleTasksGet reqId params

handleMethod _vis _mScope reqId "tasks/update" params =
  handleTasksUpdate reqId params

handleMethod _vis _mScope reqId "tasks/cancel" params =
  handleTasksCancel reqId params

handleMethod _vis _mScope reqId method _params = do
  pure $ jsonRpcError reqId (-32601) ("Method not found: " <> method)

-- ----------------------------------------------------------------------------
-- Capabilities and version negotiation
-- ----------------------------------------------------------------------------

-- | Our advertised capabilities. Both 'extensions' (the 2026-07-28
-- canonical location for extension negotiation) and 'experimental' (used
-- by the original SEP-2663 Tasks PR) are populated so clients on either
-- shape recognise that we speak Tasks.
serverCapabilities :: Aeson.Value
serverCapabilities = Aeson.object
  [ "tools" .= Aeson.object []
  , "extensions" .= Aeson.object
      [ Aeson.Key.fromText tasksExtensionKey .= Aeson.object [] ]
  , "experimental" .= Aeson.object
      [ "ext-tasks" .= Aeson.object [] ]
  ]

-- | Pick the highest mutually supported protocol version, or
-- 'defaultProtocolVersion' when the client did not send one (or sent
-- one we do not recognise — per spec the client must tolerate this).
negotiateProtocolVersion :: Aeson.Value -> Text
negotiateProtocolVersion params = case params of
  Aeson.Object obj -> case Aeson.KeyMap.lookup "protocolVersion" obj of
    Just (Aeson.String clientVer)
      | clientVer `elem` supportedProtocolVersions -> clientVer
    _ -> defaultProtocolVersion
  _ -> defaultProtocolVersion

-- | Detect whether the client has opted in to Tasks for THIS request.
-- Looks in two places:
--   1. '_meta.io.modelcontextprotocol/tasks' (2026-07-28 reverse-DNS form)
--   2. '_meta.tasks' (short legacy form some early clients use)
-- Without an opt-in we return the synchronous fallback (the existing
-- text-encoded "{status:'compiling'}" payload), keeping 2025-era clients
-- working unchanged.
clientWantsTasks :: Aeson.Value -> Bool
clientWantsTasks params = case params of
  Aeson.Object obj -> case Aeson.KeyMap.lookup "_meta" obj of
    Just (Aeson.Object meta) ->
      hasTrueKey (Aeson.Key.fromText tasksExtensionKey) meta
        || hasTrueKey "tasks" meta
        || hasTrueKey "ext-tasks" meta
    _ -> False
  _ -> False
 where
  hasTrueKey k m = case Aeson.KeyMap.lookup k m of
    Just (Aeson.Bool True) -> True
    Just (Aeson.Object _) -> True  -- presence of a config object = opt-in
    _ -> False

-- | Log client identifiers carried in '_meta' when present. New clients
-- (2026-07-28) put this on every request instead of in 'initialize'.
logClientInfo :: Aeson.Value -> AppM ()
logClientInfo params = case params of
  Aeson.Object obj -> case Aeson.KeyMap.lookup "_meta" obj of
    Just (Aeson.Object meta) ->
      case Aeson.KeyMap.lookup "io.modelcontextprotocol/clientInfo" meta of
        Just info -> do
          env <- ask
          liftIO $ logInfo env.logger "MCP client info"
            [("clientInfo", info)]
        Nothing -> pure ()
    _ -> pure ()
  _ -> pure ()

-- ----------------------------------------------------------------------------
-- Tool list
-- ----------------------------------------------------------------------------

-- | Build the list of tools from deployment metadata.
-- Visibility controls which tools are included:
--   showFunctions && showEvaluate → include per-function evaluation tools
--   showFiles                     → include file browsing tools
buildToolList :: Visibility -> Maybe Text -> AppM [Aeson.Value]
buildToolList vis mScope = do
  fnTools <- if vis.showFunctions && vis.showEvaluate
    then do
      entries <- collectMetadataEntries mScope
      -- Per the MCP spec, a tool's version belongs in `_meta` (custom
      -- metadata), not inside `inputSchema`. Map each deployment to its
      -- version so every function tool advertises the deployment version.
      metas <- collectDeploymentMetadata mScope
      let versionByDep = Map.fromList
            [ (d, m.metaDeploymentVersion) | (d, m) <- metas ]
          toolNames = buildToolNames entries
      -- A flat tool whose rule has an input named like the reserved
      -- @presumption@ key is not listed (U3 option A, 2026-11-17).
      env <- ask
      listable <- fmap concat $ forM toolNames \t@(tn, deployId, fn) ->
        case presumptionCollision fn.fsParameters of
          Just input -> do
            liftIO $ logWarn env.logger "MCP tool not listed: an input is named like the reserved presumption key"
              [ ("toolName", Aeson.toJSON tn)
              , ("deploymentId", Aeson.toJSON deployId)
              , ("functionName", Aeson.toJSON fn.fsName)
              , ("input", Aeson.toJSON input)
              ]
            pure []
          _ -> pure [t]
      pure [ Aeson.object $
        [ "name" .= tn
        , "description" .= ("L4 Rule: " <> fn.fsDescription <> " [" <> deployId <> "/" <> fn.fsName <> "]")
        , "inputSchema" .= mcpToolSchema fn
        ]
        <> case Map.lookup deployId versionByDep of
             Just v | not (Text.null v) -> ["_meta" .= Aeson.object ["version" .= v]]
             _                          -> []
        | (tn, deployId, fn) <- listable
        ]
    else pure []

  let fileTools = if vis.showFiles then fileToolDefinitions else []

  pure (fnTools ++ fileTools)

-- | A flat tool's schema with 'presumptionKey' added beside the inputs.
addPresumption :: Aeson.Value -> Aeson.Value
addPresumption = \case
  Aeson.Object o ->
    let props = case Aeson.KeyMap.lookup "properties" o of
          Just (Aeson.Object ps) -> ps
          _ -> Aeson.KeyMap.empty
    in Aeson.Object $ Aeson.KeyMap.insert "properties"
         (Aeson.Object (Aeson.KeyMap.insert (Aeson.Key.fromText presumptionKey) presumptionSchema props)) o
  v -> v

mcpToolSchema :: FunctionSummary -> Aeson.Value
mcpToolSchema fn = addPresumption (sanitizeParameters fn.fsParameters)

fileToolDefinitions :: [Aeson.Value]
fileToolDefinitions =
  [ Aeson.object
    [ "name" .= ("list_files" :: Text)
    , "description" .= ("Tooling: List .l4 files and their exports in a deployment" :: Text)
    , "inputSchema" .= Aeson.object
        [ "type" .= ("object" :: Text)
        , "properties" .= Aeson.object
            [ "deployment" .= Aeson.object
                [ "type" .= ("string" :: Text)
                , "description" .= ("Omit for all deployments" :: Text)
                ]
            ]
        ]
    ]
  , Aeson.object
    [ "name" .= ("read_file" :: Text)
    , "description" .= ("Tooling: Read .l4 source file content, optionally a line range" :: Text)
    , "inputSchema" .= Aeson.object
        [ "type" .= ("object" :: Text)
        , "properties" .= Aeson.object
            [ "deployment" .= Aeson.object
                [ "type" .= ("string" :: Text)
                ]
            , "path" .= Aeson.object
                [ "type" .= ("string" :: Text)
                , "description" .= ("e.g. rules/main.l4" :: Text)
                ]
            , "lines" .= Aeson.object
                [ "type" .= ("string" :: Text)
                , "description" .= ("start:end (e.g. 85:89)" :: Text)
                ]
            ]
        , "required" .= (["deployment", "path"] :: [Text])
        ]
    ]
  , Aeson.object
    [ "name" .= ("search_identifier" :: Text)
    , "description" .= ("Tooling: Find definitions and references of an L4 identifier. Text-based, may match in comments. " <> identifierSyntax)
    , "inputSchema" .= Aeson.object
        [ "type" .= ("object" :: Text)
        , "properties" .= Aeson.object
            [ "identifier" .= Aeson.object
                [ "type" .= ("string" :: Text)
                , "description" .= ("One L4 name as written, e.g. `the greater of`" :: Text)
                ]
            , "deployment" .= Aeson.object
                [ "type" .= ("string" :: Text)
                , "description" .= ("Omit for all deployments" :: Text)
                ]
            , "file" .= Aeson.object
                [ "type" .= ("string" :: Text)
                , "description" .= ("Scope to one file" :: Text)
                ]
            ]
        , "required" .= (["identifier"] :: [Text])
        ]
    ]
  , Aeson.object
    [ "name" .= ("search_text" :: Text)
    , "description" .= ("Tooling: Search .l4 source files line by line, like grep -E -i. Returns matching lines with context." :: Text)
    , "inputSchema" .= Aeson.object
        [ "type" .= ("object" :: Text)
        , "properties" .= Aeson.object
            [ "query" .= Aeson.object
                [ "type" .= ("string" :: Text)
                , "description" .= patternSyntax
                ]
            , "deployment" .= Aeson.object
                [ "type" .= ("string" :: Text)
                , "description" .= ("Omit for all deployments" :: Text)
                ]
            , "file" .= Aeson.object
                [ "type" .= ("string" :: Text)
                , "description" .= ("Scope to one file" :: Text)
                ]
            ]
        , "required" .= (["query"] :: [Text])
        ]
    ]
  ]

-- | Sanitize a name for use as a tool name.
sanitizeName :: Int -> Text -> Text
sanitizeName = asciiName "rule"

-- | The tool name of every function, at most 'maxToolNameLength' long. A name
-- that functions of several deployments share ends in as much of the
-- deployment id as tells them apart ('deploymentPart').
-- One that several functions of the same deployment share (@section 33D(1)@
-- and @section 33D-1@, or two names that differ only past the cut) ends in a
-- code made from the L4 name, or a call to one would run the other.
--
-- Two files of a deployment may export the same name. That is one tool, for
-- the later of the two, which is the one that a call runs.
buildToolNames :: [(Text, FunctionSummary)] -> [(Text, Text, FunctionSummary)]
buildToolNames entries =
  let maxLen = maxToolNameLength
      groups :: Map Text (Map (Text, Text) FunctionSummary)
      groups = Map.fromListWith Map.union
        [ (sanitizeName maxLen fn.fsName, Map.singleton (deployId, fn.fsName) fn)
        | (deployId, fn) <- entries
        ]
  in concatMap (\(key, grp) ->
    case [(deployId, fn) | ((deployId, _), fn) <- Map.toList grp] of
      [(deployId, fn)] -> [(key, deployId, fn)]
      fns ->
        [ let (own, others) = List.partition (== deployId) (map fst fns)
              depSuffix = if null others then ""
                else "-" <> deploymentPart deployId (map (sanitizeName maxLen) others)
              nameSuffix = if length own > 1 then "-" <> nameCode 6 fn.fsName else ""
              suffix = depSuffix <> nameSuffix
          in (sanitizeName (maxLen - Text.length suffix) fn.fsName <> suffix, deployId, fn)
        | (deployId, fn) <- fns
        ]
    ) (Map.toList groups)

-- | How long 'buildToolNames' lets a tool name be: four short of the 64 that
-- Anthropic's rule (@^[a-zA-Z0-9_-]{1,64}$@) allows. It cuts the function's own
-- name so that what follows fits: a hyphen and at most 'maxDeploymentPart' for
-- the deployment, and a hyphen and 6 for the code of a name that several
-- functions of the deployment share, which leaves 20 for the function.
maxToolNameLength :: Int
maxToolNameLength = 60

-- | The most that a tool name takes of a deployment id, not counting the
-- hyphen before it. A deployment id may be 128 characters long
-- (@ControlPlane.maxDeploymentIdLength@).
maxDeploymentPart :: Int
maxDeploymentPart = 32

-- | What a tool name says of its deployment: the shortest start of the
-- deployment id, as 'sanitizeName' writes it, that no other deployment's has,
-- if that is at most 'maxDeploymentPart' long. Where it is longer, or where
-- another deployment's id is the same once sanitized (@Gebühr-1@ and
-- @Gebuhr-1@, or two ids that agree in their first 60 characters), what tells
-- them apart is a code made from the whole id, after as much of its start as
-- is left of 'maxDeploymentPart'.
deploymentPart :: Text -> [Text] -> Text
deploymentPart deployId others
  | sanitizedDep `elem` others || n > maxDeploymentPart =
      let stem = Text.dropWhileEnd (== '-') (Text.take (maxDeploymentPart - 7) sanitizedDep)
      in (if Text.null stem then "" else stem <> "-") <> nameCode 6 deployId
  | otherwise = Text.take n sanitizedDep
 where
  sanitizedDep = sanitizeName maxToolNameLength deployId
  n = findUniquePrefix sanitizedDep others

findUniquePrefix :: Text -> [Text] -> Int
findUniquePrefix dep others = go 1
 where
  go n
    | n >= Text.length dep = Text.length dep
    | all (\o -> Text.take n o /= Text.take n dep) others = n
    | otherwise = go (n + 1)

-- ----------------------------------------------------------------------------
-- tools/call dispatch
-- ----------------------------------------------------------------------------

callTool :: Visibility -> Maybe Text -> Maybe Aeson.Value -> Text -> Bool -> Bool -> Aeson.Value -> AppM Aeson.Value
callTool vis mScope reqId toolName tasksRequested presumptionBesideArguments arguments = do
  case toolName of
    "list_files" | vis.showFiles -> callListFiles mScope reqId arguments
    "read_file" | vis.showFiles -> callReadFile mScope reqId arguments
    "search_identifier" | vis.showFiles -> callSearchIdentifier mScope reqId arguments
    "search_text" | vis.showFiles -> callSearchText mScope reqId arguments
    _ -> callFunctionTool vis mScope reqId toolName tasksRequested presumptionBesideArguments arguments

-- | Execute a function evaluation tool call.
-- When the deployment is still compiling AND the client opted in to the
-- Tasks extension via _meta, we return a task handle and continue work
-- in the background. Otherwise we fall back to the legacy synchronous
-- "{status:'compiling'}" text payload that 2025-era clients understand.
callFunctionTool :: Visibility -> Maybe Text -> Maybe Aeson.Value -> Text -> Bool -> Bool -> Aeson.Value -> AppM Aeson.Value
callFunctionTool vis mScope reqId toolName tasksRequested presumptionBesideArguments arguments = do
  env <- ask
  entries <- collectMetadataEntries mScope
  let toolMap = Map.fromList
        [ (tn, (deployId, fn.fsName, fn.fsParameters))
        | (tn, deployId, fn) <- buildToolNames entries
        ]

  case Map.lookup toolName toolMap of
    Nothing -> do
      -- A tool that would have been an export the deploy left out is
      -- answered with why, as the REST 404 is, when the caller may see
      -- functions; any other name is unknown.
      refused <- collectRefusedExports vis mScope
      let wouldBe r = toolName == r.reName || toolName == sanitizeName 60 r.reName
      case [r | (_, r) <- refused, wouldBe r] of
        (r : _) -> do
          liftIO $ logWarn env.logger "MCP tool call to a refused export"
            [("toolName", Aeson.toJSON toolName)]
          pure $ jsonRpcError reqId (-32602) ("Unknown tool: " <> toolName <> ": " <> refusedExportReason r)
        [] -> do
          liftIO $ logWarn env.logger "MCP tool not found"
            [("toolName", Aeson.toJSON toolName)]
          pure $ jsonRpcError reqId (-32602) ("Unknown tool: " <> toolName)
    Just (deployId, fnName, params) -> do
      liftIO $ logInfo env.logger "MCP tool called"
        [ ("toolName", Aeson.toJSON toolName)
        , ("deploymentId", Aeson.toJSON deployId)
        , ("functionName", Aeson.toJSON fnName)
        , ("tasksRequested", Aeson.toJSON tasksRequested)
        ]
      let reverseMap = buildPropertyReverseMap params
      -- A call that cannot be honoured is an error RESULT (isError), and is
      -- never queued as a task. (That is the server's refusal of the call, and
      -- not a rule's REFUSE: a rule that refuses is answered, without isError.)
      -- It is decided without waiting for a deployment that is compiling, but
      -- see below for one that failed or has not been compiled.
      --
      -- The message is the server's own and is sent as written: it names the
      -- rule's inputs as the rule spells them, which the reverse map would
      -- rewrite to the names the tool lists them under (an input called
      -- `presumption?` would be reported as 'presumption').
      --
      -- A deployment that failed to compile is answered with its failure
      -- instead, as a call it would have honoured is: the tool, and the inputs
      -- the refusal reads, come from what it listed before it failed, which may
      -- be a cache from before a restart, so "`arguments` is not an input of
      -- this rule" misled a caller about a deployment that serves nothing. One
      -- not compiled since a restart (--lazy-load) is compiled first to find
      -- out, so such a refusal starts the compile and may wait for it for up
      -- to two seconds, as a call it would honour does; one still compiling
      -- then, or before, is refused as before (decided by Claude 2026-12-05,
      -- pending Meng's review; review of the sync of main).
      let refuseNow msg = pure $ evalResultToToolResponse reqId Map.empty
            (ToolFailed (Text.Encoding.decodeUtf8 (LBS.toStrict (jsonError msg))))
          failed err = pure $ jsonRpcError reqId (-32000) ("Deployment failed: " <> err)
          refuse msg = do
            registry <- liftIO $ readTVarIO env.deploymentRegistry
            case Map.lookup (DeploymentId deployId) registry of
              Just (DeploymentFailed err) -> failed err
              Just (DeploymentPending _) -> do
                compiled <- tryCompileWithTimeout (DeploymentId deployId) 2_000_000
                case compiled of
                  CompilationError err -> failed err
                  _ -> refuseNow msg
              _ -> refuseNow msg
      case (presumptionCollision params, buildMcpCall reverseMap params arguments) of
        _ | presumptionBesideArguments -> refuse presumptionBesideArgumentsMessage
        (Just input, _) -> refuse (presumptionCollisionMessage input)
        (_, Left msg) -> refuse msg
        (_, Right call) -> do
          let did = DeploymentId deployId
          compResult <- tryCompileWithTimeout did 2_000_000
          case compResult of
            CompilationReady fns meta ->
              case Map.lookup fnName fns of
                Just vf -> do
                  evalResult <- runMcpEvaluation vf call
                  pure $ evalResultToToolResponse reqId reverseMap evalResult
                Nothing ->
                  pure $ jsonRpcError reqId (-32602) (functionNotFound vis meta fnName)
            CompilationInProgress
              | tasksRequested ->
                  spawnEvaluationTask vis reqId did fnName reverseMap call
              | otherwise ->
                  pure $ mcpTextResult reqId
                    "{\"status\":\"compiling\",\"retryAfterMs\":2000}" False
            CompilationError err ->
              -- 2026-07-28 reassigns -32002 to MissingResource (JSON-RPC standard
              -- aliasing). Use -32000 (server-defined) for "deployment failed
              -- to compile" — this code is in the JSON-RPC server-error band
              -- and has no protocol meaning attached to it.
              pure $ jsonRpcError reqId (-32000) ("Deployment failed: " <> err)

-- | Whether a @tools/call@'s params carry a @presumption@ of their own, beside
-- @arguments@: the shape of the HTTP body, where it is read, and not of a tool
-- call, where it is an argument of the tool and is dropped here. A null is a key
-- left out.
misplacedPresumption :: Aeson.Object -> Bool
misplacedPresumption obj =
  case Aeson.KeyMap.lookup (Aeson.Key.fromText presumptionKey) obj of
    Just v -> v /= Aeson.Null
    Nothing -> False

-- | Why a call whose params carry a @presumption@ beside @arguments@ is
-- refused, and where the key goes. A request that asked for @"hard"@ and had the
-- key dropped would be answered soft with a success.
presumptionBesideArgumentsMessage :: Text
presumptionBesideArgumentsMessage =
  "presumption was sent beside `arguments` in the request's params, where it is not read. "
    <> "It is an argument of the tool: put it inside the call's `arguments`, "
    <> "with the rule's inputs: {\"arguments\": {\"presumption\": \"hard\", ...}}."

-- | Why a call with an @arguments@ wrapper is refused, and where the inputs go.
-- A tool's schema lists the rule's inputs at the top level.
strayArgumentsMessage :: Text
strayArgumentsMessage =
  "`arguments` is not an input of this rule, so this call is refused: put the rule's inputs, "
    <> "and `presumption` if you send it, at the top level of the call, not inside an `arguments` object: "
    <> "{\"some input\": ..., \"presumption\": \"hard\"}."

-- | Why a call to a rule with an input named like the reserved key is refused.
-- Where the key would be read as the switch, the input of that name could
-- never be given, and where it would be read as the input, a request for
-- @"hard"@ would be answered softly with no error; so neither is done.
presumptionCollisionMessage :: Text -> Text
presumptionCollisionMessage input =
  "This rule cannot be called through MCP: it has an input named '" <> input
    <> "', which is the name MCP reserves for the presumption switch (\"soft\" or \"hard\"), "
    <> "so the switch could be mistaken for the input or the input for the switch. "
    <> "Rename the input in the rule, or call the rule over HTTP, where the inputs are nested under \"arguments\"."

-- | What a @tools/call@ carries once its arguments are split: the function's
-- inputs, and the presumption switch.
data McpCall = McpCall
  { inputs    :: [(Text, Maybe FnLiteral)]
  , presumption :: Presumption
  -- ^ The call's reserved @presumption@ argument ('presumptionKey'); soft when
  -- the call does not send one, as @/evaluation@ reads it.
  }

-- | Split a tools/call invocation into a 'McpCall', applying the
-- reverse-mapping from sanitized JSON keys to original L4 identifiers. The
-- function's parameters are the ones its tool was listed with
-- ('FunctionSummary.fsParameters').
--
-- A tool is flat: the rule's inputs are the call's arguments. An @arguments@ on
-- it is refused ('strayArgumentsMessage') unless the function declares an input
-- of that name, as the tool lists it ('inputSanitizedTo'), in which case it is
-- an input as any other. Every other key is an input, @startTime@ and @events@
-- included; they have no meaning of their own.
--
-- The reserved @presumption@ argument ('presumptionKey') is read on every
-- function tool and is never an input; a rule with an input of that name is
-- refused before this is called ('presumptionCollision'). It is @"soft"@ or
-- @"hard"@ and anything else is refused ('Left'), naming what was sent, rather
-- than read as soft; a @null@ is a key left out, as in HTTP.
buildMcpCall :: Map Text Text -> Parameters -> Aeson.Value -> Either Text McpCall
buildMcpCall reverseMap params arguments = case arguments of
  Aeson.Object obj -> do
    presumption <- readPresumption (present (Aeson.Key.fromText presumptionKey) obj)
    -- A key called `arguments` that is not one of the rule's inputs is a
    -- wrapper put around the inputs. It used to be dropped and the call
    -- answered from what was left: a MAYBE read as NOTHING, a defaulted input
    -- taking its default, with a success. It is refused, saying where the
    -- inputs go. A null is a key left out, and a rule that has an input of that
    -- name reads it as that input.
    case Aeson.KeyMap.lookup "arguments" obj of
      Just v | v /= Aeson.Null, Maybe.isNothing (inputSanitizedTo "arguments" params) -> Left strayArgumentsMessage
      _ -> Right ()
    pure McpCall
      { inputs = pairs (without [presumptionKey] obj)
      , presumption
      }
  _ -> Right McpCall { inputs = [], presumption = PresumeSoft }
 where
  readPresumption = \case
    Nothing -> Right PresumeSoft
    Just v -> case Aeson.Types.parseEither Aeson.parseJSON v of
      Right p -> Right p
      Left _ ->
        Left $ "presumption must be \"soft\" or \"hard\", not "
          <> Text.Encoding.decodeUtf8 (LBS.toStrict (Aeson.encode v))
  without keys o = Map.toList (Map.withoutKeys (Aeson.KeyMap.toMapText o) (Set.fromList keys))
  pairs kvs =
    [ (Map.findWithDefault k k reverseMap, remapFnLiteralKeys reverseMap <$> parseFnLiteral v)
    | (k, v) <- kvs
    ]
  -- the field, with a null as absent
  present key o =
    case Aeson.KeyMap.lookup key o of
      Just v | v /= Aeson.Null -> Just v
      _ -> Nothing

-- | How an MCP evaluation came out: the encoded answer; the encoded
-- refusal, the same JSON an evaluation request's 200 carries for it; or the
-- message of an error.
data ToolOutcome
  = ToolAnswered Text
  | ToolRefused Text
  | ToolFailed Text
  deriving stock (Eq, Show)

-- | Convert the synchronous evaluation result into the MCP @tools/call@
-- JSON-RPC response shape.
evalResultToToolResponse :: Maybe Aeson.Value -> Map Text Text -> ToolOutcome -> Aeson.Value
evalResultToToolResponse reqId reverseMap = jsonRpcResult reqId . evalResultToToolPayload reverseMap

-- | Like 'evalResultToToolResponse' but produces ONLY the result body
-- (omitting JSON-RPC envelope). Used to store completed-task payloads.
--
-- A refusal is a result without @isError@, as an answer is: the rules
-- declined to answer, which is not a failure of the tool, so a client relays
-- it rather than retrying or counting a failed call (ruled 2026-11-02, on
-- #762). Its text is the refusal as the service writes it everywhere (tagged
-- Refused). An error is a result with @isError@. The text of either has the
-- request's field names put back in it, as the text of a refusal did when it
-- was an error result.
evalResultToToolPayload :: Map Text Text -> ToolOutcome -> Aeson.Value
evalResultToToolPayload reverseMap = \case
  ToolFailed errMsg -> toolBody (sanitizeFieldNamesInText reverseMap errMsg) True
  ToolRefused refusal -> toolBody (sanitizeFieldNamesInText reverseMap refusal) False
  ToolAnswered resultVal -> toolBody (sanitizeWarnings reverseMap resultVal) False
 where
  toolBody content flagged = Aeson.object $
    [ "content" .= [ Aeson.object
        [ "type" .= ("text" :: Text)
        , "text" .= content
        ]
      ]
    ] <> [ "isError" .= True | flagged ]

-- | The warnings of an answer (legalese/l4-ide#1390), with the rule's input
-- names put as the tool lists them, as the text of an error has them
-- ('sanitizeFieldNamesInText'): a warning that says @did you mean 'factor to
-- apply'?@ to a caller whose tool lists @factor-to-apply@ names an input it
-- cannot send. An answer with no warnings is returned as it is, and the rest of
-- one that has them is not touched.
sanitizeWarnings :: Map Text Text -> Text -> Text
sanitizeWarnings reverseMap answer = case Aeson.decodeStrict (Text.Encoding.encodeUtf8 answer) of
  Just (Aeson.Object o)
    | Just (Aeson.Object c) <- Aeson.KeyMap.lookup "contents" o
    , Just (Aeson.Array ws) <- Aeson.KeyMap.lookup "warnings" c ->
        let put = \case
              Aeson.String t -> Aeson.String (sanitizeFieldNamesInText reverseMap t)
              other -> other
            contents = Aeson.KeyMap.insert "warnings" (Aeson.Array (fmap put ws)) c
        in Text.Encoding.decodeUtf8 . LBS.toStrict . Aeson.encode . Aeson.Object $
             Aeson.KeyMap.insert "contents" (Aeson.Object contents) o
  _ -> answer

-- | Run evaluation for an MCP tool call.
runMcpEvaluation :: ValidatedFunction -> McpCall -> AppM ToolOutcome
runMcpEvaluation vf call = do
  cfg <- asks (.options)
  liftIO $ runMcpEvaluationIO cfg vf call

-- | Run an MCP call's evaluation. The tasks worker calls it too, so it takes
-- the options and not the request's environment.
--
runMcpEvaluationIO :: Options -> ValidatedFunction -> McpCall -> IO ToolOutcome
runMcpEvaluationIO cfg vf call =
      case Map.lookup JL4 vf.fnEvaluator of
        Nothing -> pure $ ToolFailed "No evaluator available"
        Just runFn ->
          fmap mcpOutcome $ withEvalLimits cfg $
            runExceptT (runFn.runFunction call.inputs Nothing TraceNone False call.presumption)

-- | An evaluation's outcome as an MCP result: the answer, the refusal or the
-- error, each as the text the evaluation request answers it with.
mcpOutcome :: Either (LimitHit, Int64) (Either EvaluatorError ResponseWithReason, Int64) -> ToolOutcome
mcpOutcome = \case
  Left _ -> ToolFailed "Evaluation resource limit exceeded"
  -- An evaluation's answer and its error are both the body the HTTP
  -- route returns, so each states its report (UNKNOWN-EVALUATION-SPEC
  -- U7b), an undetermined result's 422 among the errors. A refusal's body
  -- is the one the evaluation request answers it with, a 200 tagged Refused.
  Right (Left err, _) ->
    let encoded = Text.Encoding.decodeUtf8 (LBS.toStrict (Aeson.encode (SimpleError err)))
    in case err of
         EvaluatorRefused _ _ -> ToolRefused encoded
         _ -> ToolFailed encoded
  Right (Right rwr, _) ->
    ToolAnswered (Text.Encoding.decodeUtf8 (LBS.toStrict (Aeson.encode (SimpleResponse rwr))))

-- ----------------------------------------------------------------------------
-- Tasks extension (2026-07-28)
-- ----------------------------------------------------------------------------

-- | Default TTL for in-memory tasks before the sweeper reaps them.
defaultTaskTtlSeconds :: Int
defaultTaskTtlSeconds = 3600

-- | How often clients should poll @tasks/get@ for our compile-then-eval
-- workload. Compilation usually completes within a few seconds.
defaultTaskPollIntervalMs :: Int
defaultTaskPollIntervalMs = 1000

-- | Spawn a background task that waits for compilation to finish, runs
-- the evaluation, and stores the result. Returns the JSON-RPC response
-- carrying the task handle so the client can begin polling immediately.
spawnEvaluationTask
  :: Visibility
  -> Maybe Aeson.Value
  -> DeploymentId
  -> Text
  -> Map Text Text
  -> McpCall
  -> AppM Aeson.Value
spawnEvaluationTask vis reqId did fnName reverseMap call = do
  env <- ask
  taskIdRaw <- liftIO UUID.nextRandom
  now <- liftIO getCurrentTime
  let taskId = TaskId (UUID.toText taskIdRaw)
  let cfg = env.options
  -- Spawn the worker first so we can store its Async handle in the task.
  workerAsync <- liftIO $ async $ runEvalWorker vis env cfg taskId did fnName reverseMap call
  let initial = TaskState
        { tsStatus = TaskPending
        , tsResult = Nothing
        , tsError = Nothing
        , tsCreatedAt = now
        , tsTtlSeconds = defaultTaskTtlSeconds
        , tsAsync = Just workerAsync
        }
  liftIO $ atomically $ modifyTVar' env.mcpTasks (Map.insert taskId initial)
  liftIO $ logInfo env.logger "MCP task created"
    [ ("taskId", Aeson.toJSON taskId.unTaskId)
    , ("deploymentId", Aeson.toJSON did.unDeploymentId)
    , ("functionName", Aeson.toJSON fnName)
    ]
  pure $ jsonRpcResult reqId (taskHandleJson taskId TaskPending Nothing Nothing)

-- | Background worker: poll the deployment registry until compilation
-- finishes (or fails), then run the evaluation and store the outcome on
-- the task. Cancelled mid-flight via @tasks/cancel@.
runEvalWorker
  :: Visibility
  -> AppEnv
  -> Options
  -> TaskId
  -> DeploymentId
  -> Text
  -> Map Text Text
  -> McpCall
  -> IO ()
runEvalWorker vis env cfg taskId did fnName reverseMap call = do
  outcome <- catchSomeException $ waitForCompileAndEval
  finaliseTask env taskId outcome
 where
  waitForCompileAndEval = do
    -- Poll registry up to compileTimeout seconds.
    let deadlineMicros = cfg.compileTimeout * 1_000_000
    mFns <- pollForReady env did deadlineMicros
    case mFns of
      Left err -> pure (ToolFailed err)
      Right (fns, meta) -> do
        atomically $ modifyTVar' env.mcpTasks $ Map.adjust
          (\t -> t { tsStatus = TaskWorking }) taskId
        case Map.lookup fnName fns of
          Nothing -> pure $ ToolFailed (functionNotFound vis meta fnName)
          Just vf -> runMcpEvaluationIO cfg vf call

  catchSomeException io = io `catch` \(e :: SomeException) ->
    pure $ ToolFailed ("Task crashed: " <> Text.pack (show e))

  finaliseTask appEnv tid result = do
    let payload = evalResultToToolPayload reverseMap result
    atomically $ modifyTVar' appEnv.mcpTasks $ Map.adjust
      (\t -> case t.tsStatus of
        TaskCancelled -> t  -- cancellation wins
        _ -> t { tsStatus = TaskCompleted
               , tsResult = Just payload
               , tsAsync = Nothing
               }
      ) tid
    logInfo appEnv.logger "MCP task completed"
      [("taskId", Aeson.toJSON tid.unTaskId)]

-- | Poll the deployment registry until a deployment becomes Ready, fails,
-- or the deadline is hit. Uses a fixed 250ms tick for simplicity; the
-- compile completes in the order of seconds so the overhead is negligible.
pollForReady
  :: AppEnv
  -> DeploymentId
  -> Int
  -> IO (Either Text (Map Text ValidatedFunction, DeploymentMetadata))
pollForReady env did deadlineMicros = go 0
 where
  tickMicros = 250_000 :: Int
  go elapsed
    | elapsed >= deadlineMicros =
        pure $ Left "Compilation timed out"
    | otherwise = do
        registry <- readTVarIO env.deploymentRegistry
        case Map.lookup did registry of
          Just (DeploymentReady fns meta) -> pure $ Right (fns, meta)
          Just (DeploymentFailed err) -> pure $ Left ("Deployment failed: " <> err)
          _ -> do
            threadDelay tickMicros
            go (elapsed + tickMicros)

-- | What a call is told when the tool it named is not a function of the
-- compiled deployment. The tool list can be older than the deployment: under
-- @--lazy-load@ it is read from the metadata cache that the service which
-- last compiled it wrote, and a cache written before the export check can
-- list an export that this build refuses. The call compiles the deployment
-- first, so its fresh metadata names the refusal, and the call says why, as
-- a call to a name the tool list leaves out does ('findRefused').
functionNotFound :: Visibility -> DeploymentMetadata -> Text -> Text
functionNotFound vis meta fnName = case findRefused vis meta fnName of
  Just r -> "Function not found: " <> refusedExportReason r
  Nothing -> "Function not found: " <> fnName

-- | The standard JSON shape for a task handle returned from @tools/call@
-- and @tasks/get@.
taskHandleJson :: TaskId -> TaskStatus -> Maybe Aeson.Value -> Maybe Text -> Aeson.Value
taskHandleJson tid status mResult mErr = Aeson.object $
  [ "resultType" .= ("task" :: Text)
  , "taskId" .= tid.unTaskId
  , "status" .= status
  , "pollIntervalMilliseconds" .= defaultTaskPollIntervalMs
  , "ttlSeconds" .= defaultTaskTtlSeconds
  ]
  <> maybe [] (\r -> ["result" .= r]) mResult
  <> maybe [] (\e -> ["error" .= Aeson.object ["message" .= e]]) mErr

-- | Look up a task by id, performing TTL-based eviction if expired.
lookupTask :: TaskId -> AppM (Maybe TaskState)
lookupTask tid = do
  env <- ask
  now <- liftIO getCurrentTime
  liftIO $ atomically $ do
    m <- readTVar env.mcpTasks
    case Map.lookup tid m of
      Nothing -> pure Nothing
      Just t
        | taskExpired now t -> do
            writeTVar env.mcpTasks (Map.delete tid m)
            pure Nothing
        | otherwise -> pure (Just t)

taskExpired :: UTCTime -> TaskState -> Bool
taskExpired now t =
  let elapsed = realToFrac (diffUTCTime now t.tsCreatedAt) :: Double
  in elapsed > fromIntegral t.tsTtlSeconds

-- | Background-callable: walk the registry and drop expired entries.
-- Exposed so the Application boot-up can fork a sweeper.
reapExpiredTasks :: TVar (Map TaskId TaskState) -> IO ()
reapExpiredTasks tv = do
  now <- getCurrentTime
  atomically $ modifyTVar' tv $ Map.filter (not . taskExpired now)

-- | Parse a @taskId@ field out of a JSON-RPC params object.
parseTaskId :: Aeson.Value -> Either Text TaskId
parseTaskId = \case
  Aeson.Object obj -> case Aeson.KeyMap.lookup "taskId" obj of
    Just (Aeson.String s) -> Right (TaskId s)
    _ -> Left "Missing or invalid 'taskId'"
  _ -> Left "Invalid params"

handleTasksGet :: Maybe Aeson.Value -> Aeson.Value -> AppM Aeson.Value
handleTasksGet reqId params = case parseTaskId params of
  Left err -> pure $ jsonRpcError reqId (-32602) err
  Right tid -> do
    mTask <- lookupTask tid
    case mTask of
      Nothing -> pure $ jsonRpcError reqId (-32000) "Task not found"
      Just t  -> pure $ jsonRpcResult reqId $
        taskHandleJson tid t.tsStatus t.tsResult t.tsError

-- | We do not currently surface any input-required tasks, so update is
-- accepted but no-op. Clients can still call it without erroring.
handleTasksUpdate :: Maybe Aeson.Value -> Aeson.Value -> AppM Aeson.Value
handleTasksUpdate reqId params = case parseTaskId params of
  Left err -> pure $ jsonRpcError reqId (-32602) err
  Right tid -> do
    mTask <- lookupTask tid
    case mTask of
      Nothing -> pure $ jsonRpcError reqId (-32000) "Task not found"
      Just t  -> pure $ jsonRpcResult reqId $
        taskHandleJson tid t.tsStatus t.tsResult t.tsError

handleTasksCancel :: Maybe Aeson.Value -> Aeson.Value -> AppM Aeson.Value
handleTasksCancel reqId params = case parseTaskId params of
  Left err -> pure $ jsonRpcError reqId (-32602) err
  Right tid -> do
    env <- ask
    mTask <- lookupTask tid
    case mTask of
      Nothing -> pure $ jsonRpcError reqId (-32000) "Task not found"
      Just t -> do
        case t.tsAsync of
          Just a -> liftIO $ cancel a
          Nothing -> pure ()
        liftIO $ atomically $ modifyTVar' env.mcpTasks $ Map.adjust
          (\s -> s { tsStatus = TaskCancelled, tsAsync = Nothing }) tid
        let cancelled = t { tsStatus = TaskCancelled }
        pure $ jsonRpcResult reqId $
          taskHandleJson tid cancelled.tsStatus cancelled.tsResult cancelled.tsError

-- ----------------------------------------------------------------------------
-- File browsing tool handlers
-- ----------------------------------------------------------------------------

-- | Does the endpoint's scope admit this deployment? On the org-wide endpoint
-- every deployment; on a scoped one (@/{id}/.mcp@) only the scope itself.
--
-- The file tools name their deployment in an argument, not in the route, so
-- they check it here: a caller with a grant for one deployment reaches that
-- deployment's route only, and an argument naming another
-- deployment must not reach past it. A deployment outside the scope is treated
-- as one that does not exist.
inScope :: Maybe Text -> Text -> Bool
inScope mScope deployId = maybe True (== deployId) mScope

callListFiles :: Maybe Text -> Maybe Aeson.Value -> Aeson.Value -> AppM Aeson.Value
callListFiles mScope reqId arguments = do
  env <- ask
  let mDeployment = getStringArg "deployment" arguments
  registry <- liftIO $ readTVarIO env.deploymentRegistry

  let deployIds = filter (inScope mScope) $ case mDeployment of
        Nothing -> [did.unDeploymentId | (did, _) <- Map.toList registry]
        Just d  -> [d]

  results <- liftIO $ mapM (\did -> do
    let deployId = DeploymentId did
    case Map.lookup deployId registry of
      Just (DeploymentReady _ meta) ->
        pure [(did, fe) | fe <- meta.metaFiles]
      _ -> do
        files <- BundleStore.listSourceFiles env.bundleStore did
        pure [(did, FileEntry (Text.pack f) []) | f <- files]
    ) deployIds

  let result = [ Aeson.object
                   [ "deployment" .= deployId
                   , "path" .= fe.fePath
                   , "exports" .= fe.feExports
                   ]
               | (deployId, fe) <- concat results
               ]

  pure $ jsonRpcResult reqId $ Aeson.object
    [ "content" .= [ Aeson.object
        [ "type" .= ("text" :: Text)
        , "text" .= Text.Encoding.decodeUtf8 (LBS.toStrict (Aeson.encode result))
        ]
      ]
    ]

callReadFile :: Maybe Text -> Maybe Aeson.Value -> Aeson.Value -> AppM Aeson.Value
callReadFile mScope reqId arguments = do
  env <- ask
  let mDeployment = getStringArg "deployment" arguments
      mPath = getStringArg "path" arguments
      mLines = getStringArg "lines" arguments

  case (mDeployment, mPath) of
    (Just deployId, Just rawPath) -> do
      let path = normalizeReadFilePath deployId rawPath
      mContent <- if inScope mScope deployId
        then liftIO $ BundleStore.loadSingleFile env.bundleStore deployId (Text.unpack path)
        else pure Nothing
      case mContent of
        Nothing ->
          pure $ mcpTextResult reqId "File not found" True
        Just content -> do
          let result = case mLines of
                Nothing -> content
                Just lineSpec -> case parseLineRangeMcp lineSpec of
                  Nothing -> content
                  Just (s, e) ->
                    let allLines = Text.lines content
                        total = length allLines
                        start = max 1 (min s total)
                        end' = max start (min e total)
                    in Text.unlines $ take (end' - start + 1) (drop (start - 1) allLines)
          pure $ mcpTextResult reqId result False
    _ ->
      pure $ jsonRpcError reqId (-32602) "Missing required arguments: deployment, path"

normalizeReadFilePath :: Text -> Text -> Text
normalizeReadFilePath deployId path
  | Just rest <- Text.stripPrefix ("/deployments/" <> deployId <> "/files/") path = rest
  | Just rest <- Text.stripPrefix "/deployments/" path
  , (_, rest') <- Text.breakOn "/files/" rest
  , Just rest'' <- Text.stripPrefix "/files/" rest' = rest''
  | Just rest <- Text.stripPrefix "/" path = rest
  | otherwise = path

callSearchIdentifier :: Maybe Text -> Maybe Aeson.Value -> Aeson.Value -> AppM Aeson.Value
callSearchIdentifier mScope reqId arguments = do
  env <- ask
  let mIdentifier = getStringArg "identifier" arguments
      mDeployment = getStringArg "deployment" arguments
      mFile = getStringArg "file" arguments

  case mIdentifier of
    Nothing ->
      pure $ jsonRpcError reqId (-32602) "Missing required argument: identifier"
    Just identifier -> do
      sources <- loadSourcesForSearch env mScope mDeployment mFile
      let matches = searchIdentifier identifier sources
          hint = "No definitions or references. " <> identifierSyntax
      pure $ mcpTextResults reqId $
        matchesJson matches : [hint | null matches]

callSearchText :: Maybe Text -> Maybe Aeson.Value -> Aeson.Value -> AppM Aeson.Value
callSearchText mScope reqId arguments = do
  env <- ask
  let mQuery = getStringArg "query" arguments
      mDeployment = getStringArg "deployment" arguments
      mFile = getStringArg "file" arguments

  case mQuery of
    Nothing ->
      pure $ jsonRpcError reqId (-32602) "Missing required argument: query"
    Just query -> do
      sources <- loadSourcesForSearch env mScope mDeployment mFile
      let pats = compilePatterns query
          matches = searchTextWith pats sources
          -- never the query: a scoped endpoint's answer mustn't show it
          elsewhere = case (mFile, mDeployment) of
            (Just _, _) -> "drop `file` to search every file"
            (Nothing, Just _) -> "drop `deployment` to search every deployment"
            _ -> "search_identifier for one whole L4 name"
      pure $ mcpTextResults reqId $
        matchesJson matches
          : maybe [] pure (invalidPatternNote pats)
          <> [noMatchHint elsewhere | null matches]

-- | The matches as JSON: always the first content item of a search result.
matchesJson :: [SearchMatch] -> Text
matchesJson = Text.Encoding.decodeUtf8 . LBS.toStrict . Aeson.encode . map matchToJson

loadSourcesForSearch :: AppEnv -> Maybe Text -> Maybe Text -> Maybe Text -> AppM (Map FilePath Text)
loadSourcesForSearch env mScope mDeployment mFile = do
  registry <- liftIO $ readTVarIO env.deploymentRegistry
  let deployIds = filter (inScope mScope) $ case mDeployment of
        Nothing -> [did.unDeploymentId | (did, _) <- Map.toList registry]
        Just d  -> [d]

  allSources <- liftIO $ fmap Map.unions $ mapM (\did -> do
    result <- (do
      (sourceMap, _) <- BundleStore.loadBundle env.bundleStore did
      let l4Only = Map.filterWithKey (\k _ -> takeExtensionText k == ".l4") sourceMap
      pure $ case mDeployment of
        Just _ -> l4Only
        Nothing -> Map.mapKeys (\k -> Text.unpack did ++ "/" ++ k) l4Only
      ) `catch` \(_ :: SomeException) -> pure Map.empty
    pure result
    ) deployIds

  case mFile of
    Nothing -> pure allSources
    Just f  -> pure $ Map.filterWithKey (\k _ -> Text.pack k == f) allSources
 where
  takeExtensionText fp = let parts = break (== '.') (reverse fp)
                         in case parts of
                              (ext, '.':_) -> '.' : reverse ext
                              _ -> ""

matchToJson :: SearchMatch -> Aeson.Value
matchToJson m = Aeson.object
  [ "file" .= m.smFile
  , "lineStart" .= m.smLineStart
  , "lineEnd" .= m.smLineEnd
  , "content" .= m.smContent
  , "isDefinition" .= m.smIsDefinition
  ]

-- | A successful result of several text items, in order. Clients that read
-- only the first still get what 'mcpTextResult' would have given them.
mcpTextResults :: Maybe Aeson.Value -> [Text] -> Aeson.Value
mcpTextResults reqId texts = jsonRpcResult reqId $ Aeson.object
  [ "content" .= [ Aeson.object [ "type" .= ("text" :: Text), "text" .= t ] | t <- texts ]
  ]

mcpTextResult :: Maybe Aeson.Value -> Text -> Bool -> Aeson.Value
mcpTextResult reqId text isError = jsonRpcResult reqId $ Aeson.object $
  [ "content" .= [ Aeson.object
      [ "type" .= ("text" :: Text)
      , "text" .= text
      ]
    ]
  ] <> if isError then ["isError" .= True] else []

getStringArg :: Text -> Aeson.Value -> Maybe Text
getStringArg key (Aeson.Object obj) = case Aeson.KeyMap.lookup (Aeson.Key.fromText key) obj of
  Just (Aeson.String s) -> Just s
  _ -> Nothing
getStringArg _ _ = Nothing

parseLineRangeMcp :: Text -> Maybe (Int, Int)
parseLineRangeMcp spec = case Text.splitOn ":" spec of
  [sText, eText] -> case (readMaybeInt (Text.unpack sText), readMaybeInt (Text.unpack eText)) of
    (Just s, Just e) | s > 0 && e >= s -> Just (s, e)
    _ -> Nothing
  _ -> Nothing
 where
  readMaybeInt s = case reads s of
    [(n, "")] -> Just (n :: Int)
    _ -> Nothing

-- ----------------------------------------------------------------------------
-- JSON-RPC helpers
-- ----------------------------------------------------------------------------

parseFnLiteral :: Aeson.Value -> Maybe FnLiteral
parseFnLiteral v = case Aeson.fromJSON v of
  Aeson.Success lit -> Just lit
  Aeson.Error _ -> Nothing

jsonRpcResult :: Maybe Aeson.Value -> Aeson.Value -> Aeson.Value
jsonRpcResult reqId result = Aeson.object $
  [ "jsonrpc" .= ("2.0" :: Text)
  , "result" .= result
  ] <> maybe [] (\i -> ["id" .= i]) reqId

jsonRpcError :: Maybe Aeson.Value -> Int -> Text -> Aeson.Value
jsonRpcError reqId code msg = Aeson.object $
  [ "jsonrpc" .= ("2.0" :: Text)
  , "error" .= Aeson.object
      [ "code" .= code
      , "message" .= msg
      ]
  ] <> maybe [] (\i -> ["id" .= i]) reqId
