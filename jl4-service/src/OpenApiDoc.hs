module OpenApiDoc (
  buildOpenApiDoc,
) where

import Shared (functionUrlNames, hasLetterOutsideAscii, sanitizeFunctionName)
import Types (DeploymentMetadata (..), FunctionSummary (..), Visibility (..))

import Data.Aeson ((.=))
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Aeson.Key
import qualified Data.Aeson.KeyMap as Aeson.KeyMap
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Map.Strict as Map
import L4.FunctionSchema (Parameters (..))
import qualified Version

-- | Build a valid OpenAPI 3.0 document from deployment metadata.
--
-- The document describes the canonical API paths for each deployment's
-- functions and files, filtered by visibility headers:
--   showFunctions → GET /functions, GET /functions/{fn}
--   showEvaluate  → POST /evaluation, POST /evaluation/batch, POST /query-plan, GET /state-graphs
--   showFiles     → GET /files, GET /files/{path}
buildOpenApiDoc
  :: Maybe Text                    -- ^ Server name/URL (for OpenAPI servers list)
  -> Visibility                    -- ^ Which paths to include
  -> [(Text, DeploymentMetadata)]  -- ^ (deploymentId, metadata) pairs (already scope-filtered)
  -> Aeson.Value
buildOpenApiDoc mServerName vis deployments =
  Aeson.object $
    [ "openapi" .= ("3.0.0" :: Text)
    , "info" .= Aeson.object
        ( [ "title" .= ("L4 Deployments" :: Text)
          -- For a single-deployment document, advertise that deployment's
          -- version (MAJOR.BREAKING.RUNNING) as the canonical OpenAPI
          -- info.version. Org-wide documents span many deployments, so they
          -- fall back to the jl4-service build version.
          , "version" .= infoVersion
          ]
          -- Surface the operator-supplied "Intended use" as
          -- the standard OpenAPI info.description when the document is
          -- scoped to a single deployment.
          <> case deployments of
               [(_, dm)] -> maybe [] (\d -> ["description" .= d]) dm.metaDescription
               _         -> []
        )
    , "paths" .= buildPaths vis deployments
    ]
    <> maybe [] (\s -> ["servers" .= [Aeson.object ["url" .= s]]]) mServerName
    <> ["components" .= buildComponents]
  where
    infoVersion :: Text
    infoVersion = case deployments of
      [(_, dm)] | not (Text.null dm.metaDeploymentVersion) -> dm.metaDeploymentVersion
      _ -> Version.serviceVersion

-- | Build the paths object from deployment metadata.
buildPaths :: Visibility -> [(Text, DeploymentMetadata)] -> Aeson.Value
buildPaths vis deployments =
  Aeson.Object $ Aeson.KeyMap.fromList $ concatMap (uncurry (buildDeploymentPaths vis)) deployments

-- | Build paths for a single deployment.
buildDeploymentPaths :: Visibility -> Text -> DeploymentMetadata -> [(Aeson.Key, Aeson.Value)]
buildDeploymentPaths vis deployId meta =
  functionListPath ++ functionPaths ++ filePaths
 where
  prefix = "/deployments/" <> deployId

  -- GET /deployments/{id}/functions — list all functions
  functionListPath
    | vis.showFunctions, not (null meta.metaFunctions) =
        [ ( Aeson.Key.fromText (prefix <> "/functions")
          , Aeson.object
              [ "get" .= Aeson.object
                  [ "summary" .= ("List functions in deployment " <> deployId :: Text)
                  , "operationId" .= ("listFunctions_" <> sanitizeOperationId deployId :: Text)
                  , "responses" .= standardResponses
                  ]
              ]
          )
        ]
    | otherwise = []

  -- Per-function paths
  functionPaths
    | vis.showFunctions = concatMap functionPath meta.metaFunctions
    | otherwise = []
  functionPath fn = buildFunctionPaths vis prefix deployId (Map.findWithDefault fn.fsName fn.fsName urlNames) fn
  urlNames = functionUrlNames (map (.fsName) meta.metaFunctions)

  -- File paths
  filePaths
    | vis.showFiles, not (null meta.metaFiles) =
        [ ( Aeson.Key.fromText (prefix <> "/files")
          , Aeson.object
              [ "get" .= Aeson.object
                  [ "summary" .= ("Browse L4 source files in deployment " <> deployId :: Text)
                  , "operationId" .= ("listFiles_" <> sanitizeOperationId deployId :: Text)
                  , "parameters" .= fileQueryParams
                  , "responses" .= standardResponses
                  ]
              ]
          )
        , ( Aeson.Key.fromText (prefix <> "/files/{path}")
          , Aeson.object
              [ "get" .= Aeson.object
                  [ "summary" .= ("Read L4 source file from deployment " <> deployId :: Text)
                  , "operationId" .= ("readFile_" <> sanitizeOperationId deployId :: Text)
                  , "parameters" .=
                      [ Aeson.object
                          [ "name" .= ("path" :: Text)
                          , "in" .= ("path" :: Text)
                          , "required" .= True
                          , "schema" .= Aeson.object ["type" .= ("string" :: Text)]
                          , "description" .= ("Relative file path (e.g. rules/main.l4)" :: Text)
                          ]
                      , Aeson.object
                          [ "name" .= ("lines" :: Text)
                          , "in" .= ("query" :: Text)
                          , "schema" .= Aeson.object ["type" .= ("string" :: Text)]
                          , "description" .= ("Line range, e.g. 10:20" :: Text)
                          ]
                      ]
                  , "responses" .= Aeson.object
                      [ "200" .= Aeson.object
                          [ "description" .= ("L4 source file content" :: Text)
                          , "content" .= Aeson.object
                              [ "text/plain" .= Aeson.object
                                  [ "schema" .= Aeson.object ["type" .= ("string" :: Text)]
                                  ]
                              ]
                          ]
                      ]
                  ]
              ]
          )
        ]
    | otherwise = []

-- | Build paths for a single function within a deployment, by its name in a URL.
buildFunctionPaths :: Visibility -> Text -> Text -> Text -> FunctionSummary -> [(Aeson.Key, Aeson.Value)]
buildFunctionPaths vis prefix deployId urlName fn =
  schemaPath ++ evaluatePaths
 where
  fnPath = prefix <> "/functions/" <> urlName
  opIdBase = sanitizeOperationId deployId <> "_" <> sanitizeOperationId opName
  -- an operation id is one function's alone, as the path is
  opName = if urlName == sanitizeFunctionName fn.fsName then fn.fsName else urlName

  -- GET /deployments/{id}/functions/{fn} — function schema
  schemaPath =
    [ ( Aeson.Key.fromText fnPath
      , Aeson.object
          [ "get" .= Aeson.object
              [ "summary" .= fn.fsDescription
              , "operationId" .= ("getFunction_" <> opIdBase :: Text)
              , "responses" .= Aeson.object
                  [ "200" .= Aeson.object
                      [ "description" .= ("Function schema" :: Text)
                      , "content" .= Aeson.object
                          [ "application/json" .= Aeson.object
                              [ "schema" .= Aeson.object
                                  [ "type" .= ("object" :: Text)
                                  , "properties" .= Aeson.object
                                      [ "name" .= Aeson.object
                                          [ "type" .= ("string" :: Text) ]
                                      , "description" .= Aeson.object
                                          [ "type" .= ("string" :: Text) ]
                                      , "parameters" .= stripNonOpenApiFields (Aeson.toJSON fn.fsParameters)
                                      , "returnType" .= Aeson.object
                                          [ "type" .= ("string" :: Text) ]
                                      ]
                                  ]
                              ]
                          ]
                      ]
                  ]
              ]
          ]
      )
    ]

  -- POST paths (evaluation, batch, query-plan) + GET state-graphs — only when showEvaluate
  evaluatePaths
    | vis.showEvaluate =
        [ ( Aeson.Key.fromText (fnPath <> "/evaluation")
          , Aeson.object
              [ "post" .= Aeson.object
                  [ "summary" .= fn.fsDescription
                  , "operationId" .= ("evaluate_" <> opIdBase :: Text)
                  , "x-return-type" .= fn.fsReturnType
                  , "requestBody" .= Aeson.object
                      [ "required" .= True
                      , "content" .= Aeson.object
                          [ "application/json" .= Aeson.object
                              [ "schema" .= evalRequestSchema fn
                              ]
                          ]
                      ]
                  , "responses" .= Aeson.object
                      [ "200" .= Aeson.object
                          [ "description" .= ("Evaluation result" :: Text)
                          , "content" .= Aeson.object
                              [ "application/json" .= Aeson.object
                                  [ "schema" .= Aeson.object
                                      [ "$ref" .= ("#/components/schemas/EvaluationResponse" :: Text)
                                      ]
                                  ]
                              ]
                          ]
                      ]
                  ]
              ]
          )
        , ( Aeson.Key.fromText (fnPath <> "/evaluation/batch")
          , Aeson.object
              [ "post" .= Aeson.object
                  [ "summary" .= ("Batch evaluate " <> fn.fsName :: Text)
                  , "operationId" .= ("batchEvaluate_" <> opIdBase :: Text)
                  , "requestBody" .= Aeson.object
                      [ "required" .= True
                      , "content" .= Aeson.object
                          [ "application/json" .= Aeson.object
                              [ "schema" .= batchRequestSchema fn
                              ]
                          ]
                      ]
                  , "responses" .= standardResponses
                  ]
              ]
          )
        , ( Aeson.Key.fromText (fnPath <> "/query-plan")
          , Aeson.object
              [ "post" .= Aeson.object
                  [ "summary" .= ("Query plan for " <> fn.fsName :: Text)
                  , "operationId" .= ("queryPlan_" <> opIdBase :: Text)
                  , "parameters" .= [queryPlanRouteParam]
                  , "requestBody" .= Aeson.object
                      [ "required" .= True
                      , "content" .= Aeson.object
                          [ "application/json" .= Aeson.object
                              [ "schema" .= evalRequestSchema fn
                              ]
                          ]
                      ]
                  , "responses" .= standardResponses
                  ]
              ]
          )
        , ( Aeson.Key.fromText (fnPath <> "/state-graphs")
          , Aeson.object
              [ "get" .= Aeson.object
                  [ "summary" .= ("State graphs for " <> fn.fsName :: Text)
                  , "operationId" .= ("stateGraphs_" <> opIdBase :: Text)
                  , "responses" .= standardResponses
                  ]
              ]
          )
        ]
    | otherwise = []

-- | @?route=true@ on a query plan: the response then has @route@.
queryPlanRouteParam :: Aeson.Value
queryPlanRouteParam = Aeson.object
  [ "name" .= ("route" :: Text), "in" .= ("query" :: Text)
  , "required" .= False
  , "schema" .= Aeson.object ["type" .= ("boolean" :: Text)]
  , "description" .= ("Add route: the question to ask next, a yes-or-no question or a choice among cases, and how many questions are left, at most and at least" :: Text)
  ]

-- | File query parameters for the /files endpoint.
fileQueryParams :: [Aeson.Value]
fileQueryParams =
  [ Aeson.object
      [ "name" .= ("file" :: Text), "in" .= ("query" :: Text)
      , "schema" .= Aeson.object ["type" .= ("string" :: Text)]
      , "description" .= ("Scope to a specific file" :: Text)
      ]
  , Aeson.object
      [ "name" .= ("identifier" :: Text), "in" .= ("query" :: Text)
      , "schema" .= Aeson.object ["type" .= ("string" :: Text)]
      , "description" .= ("Search for L4 identifier definitions and references" :: Text)
      ]
  , Aeson.object
      [ "name" .= ("search" :: Text), "in" .= ("query" :: Text)
      , "schema" .= Aeson.object ["type" .= ("string" :: Text)]
      , "description" .= ("Grep source files (case-insensitive)" :: Text)
      ]
  ]

-- | Standard 200 JSON response.
standardResponses :: Aeson.Value
standardResponses = Aeson.object
  [ "200" .= Aeson.object
      [ "description" .= ("Success" :: Text)
      , "content" .= Aeson.object
          [ "application/json" .= Aeson.object
              [ "schema" .= Aeson.object ["type" .= ("object" :: Text)]
              ]
          ]
      ]
  ]

-- | Shared component schemas.
--
-- An evaluation's 200 is an answer or a refusal, told apart by its @tag@, so
-- that a client generated from the document knows a 200 may have no result.
buildComponents :: Aeson.Value
buildComponents = Aeson.object
  [ "schemas" .= Aeson.object
      [ "EvaluationResponse" .= Aeson.object
          [ "description" .= ("An answer, tagged SimpleResponse, TraceResponse or GraphVizResponse, whose contents has the result; or a refusal, tagged Refused, whose contents is the reason the rule declines to answer, with no result." :: Text)
          , "oneOf" .= [schemaRef "EvaluationAnswer", schemaRef "EvaluationRefusal"]
          , "discriminator" .= Aeson.object
              [ "propertyName" .= ("tag" :: Text)
              , "mapping" .= Aeson.object
                  [ "SimpleResponse" .= componentPath "EvaluationAnswer"
                  , "TraceResponse" .= componentPath "EvaluationAnswer"
                  , "GraphVizResponse" .= componentPath "EvaluationAnswer"
                  , "Refused" .= componentPath "EvaluationRefusal"
                  ]
              ]
          ]
      , "EvaluationAnswer" .= Aeson.object
          [ "type" .= ("object" :: Text)
          , "required" .= (["tag", "contents"] :: [Text])
          , "properties" .= Aeson.object
              [ "tag" .= stringEnum ["SimpleResponse", "TraceResponse", "GraphVizResponse"]
              , "contents" .= Aeson.object
                  [ "type" .= ("object" :: Text)
                  , "required" .= (["result"] :: [Text])
                  , "properties" .= Aeson.object
                      [ "result" .= Aeson.object
                          [ "description" .= ("The answer, in the function's return type" :: Text) ]
                      ]
                  ]
              ]
          ]
      , "EvaluationRefusal" .= Aeson.object
          [ "type" .= ("object" :: Text)
          , "required" .= (["tag", "contents"] :: [Text])
          , "properties" .= Aeson.object
              [ "tag" .= stringEnum ["Refused"]
              , "contents" .= Aeson.object
                  [ "type" .= ("object" :: Text)
                  , "required" .= (["kind", "reason"] :: [Text])
                  , "properties" .= Aeson.object
                      [ "kind" .= stringEnum ["refused"]
                      , "reason" .= Aeson.object
                          [ "type" .= ("string" :: Text)
                          , "description" .= ("Why the rule declines to answer, as its author wrote it" :: Text)
                          ]
                      ]
                  ]
              ]
          ]
      , "BatchRequest" .= Aeson.object
          [ "type" .= ("object" :: Text)
          , "properties" .= Aeson.object
              [ "outcomes" .= Aeson.object ["type" .= ("array" :: Text)]
              , "cases" .= Aeson.object ["type" .= ("array" :: Text)]
              ]
          , "required" .= (["outcomes", "cases"] :: [Text])
          ]
      ]
  ]

-- | A reference to one of 'buildComponents'' schemas.
schemaRef :: Text -> Aeson.Value
schemaRef name = Aeson.object ["$ref" .= componentPath name]

componentPath :: Text -> Text
componentPath name = "#/components/schemas/" <> name

-- | A string that is one of these.
stringEnum :: [Text] -> Aeson.Value
stringEnum values = Aeson.object ["type" .= ("string" :: Text), "enum" .= values]

-- | Build the request body schema for evaluation endpoints.
-- Always wraps function parameters in an "arguments" key.
evalRequestSchema :: FunctionSummary -> Aeson.Value
evalRequestSchema fn =
  let props = Aeson.KeyMap.fromList
        [ ("arguments", stripNonOpenApiFields $ Aeson.toJSON fn.fsParameters) ]
      required = ["arguments" :: Text]
  in Aeson.object
    [ "type" .= ("object" :: Text)
    , "properties" .= Aeson.Object props
    , "required" .= required
    ]

-- | Build a function-specific batch request schema.
-- Cases use flat field names matching the function's parameters, plus @id.
batchRequestSchema :: FunctionSummary -> Aeson.Value
batchRequestSchema fn =
  let params = fn.fsParameters
      -- Build case item schema: @id + function parameter fields
      caseProperties = Aeson.KeyMap.fromList $
        [ ("@id", Aeson.object
            [ "description" .= ("Case identifier" :: Text)
            ])
        ] <>
        [ (Aeson.Key.fromText k, stripNonOpenApiFields $ Aeson.toJSON v)
        | (k, v) <- Map.toList params.parameterMap
        ]
      caseRequired = "@id" : params.required
  in Aeson.object
    [ "type" .= ("object" :: Text)
    , "properties" .= Aeson.object
        [ "outcomes" .= Aeson.object
            [ "type" .= ("array" :: Text)
            , "items" .= Aeson.object ["type" .= ("string" :: Text)]
            , "description" .= ("Outcome attributes to include in results" :: Text)
            ]
        , "cases" .= Aeson.object
            [ "type" .= ("array" :: Text)
            , "items" .= Aeson.object
                [ "type" .= ("object" :: Text)
                , "properties" .= Aeson.Object caseProperties
                , "required" .= caseRequired
                ]
            , "description" .= ("Input cases to evaluate" :: Text)
            ]
        ]
    , "required" .= (["outcomes", "cases"] :: [Text])
    ]

-- | Recursively strip non-OpenAPI-compliant fields from parameter schemas.
-- Removes "alias", "propertyOrder", and "x-l4-type" which are L4-specific
-- extensions. The latter is consumed by the function-schema endpoint
-- (`GET /deployments/{id}/functions/{fn}`) for chat-side rendering and is
-- not part of the OpenAPI surface.
stripNonOpenApiFields :: Aeson.Value -> Aeson.Value
stripNonOpenApiFields (Aeson.Object obj) =
  Aeson.Object $ Aeson.KeyMap.map stripNonOpenApiFields
               $ Aeson.KeyMap.delete "alias"
               $ Aeson.KeyMap.delete "propertyOrder"
               $ Aeson.KeyMap.delete "x-l4-type"
               $ Aeson.KeyMap.delete "x-sanitized-name" obj
stripNonOpenApiFields (Aeson.Array arr) =
  Aeson.Array $ fmap stripNonOpenApiFields arr
stripNonOpenApiFields v = v

-- | Sanitize a text for use as an OpenAPI operationId.
sanitizeOperationId :: Text -> Text
sanitizeOperationId name = Text.map (\c -> if isIdChar c then c else '_')
  (if hasLetterOutsideAscii name then sanitizeFunctionName name else name)
 where
  isIdChar c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_'
