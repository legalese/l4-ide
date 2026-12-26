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

  -- POST paths (evaluation, batch, query-plan) + GET ladder + GET state-graphs
  -- — only when showEvaluate. /ladder is documented under the same gate as
  -- /query-plan because it returns a strict subset of query-plan's payload.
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
                  , "responses" .= Aeson.object
                      [ "200" .= Aeson.object
                          [ "description" .= ("Every case, with its answer, refusal or error" :: Text)
                          , "content" .= Aeson.object
                              [ "application/json" .= Aeson.object
                                  [ "schema" .= batchResponseSchema fn ]
                              ]
                          ]
                      ]
                  ]
              ]
          )
        , ( Aeson.Key.fromText (fnPath <> "/query-plan")
          , Aeson.object
              [ "post" .= Aeson.object
                  [ "summary" .= ("Query plan for " <> fn.fsName :: Text)
                  , "operationId" .= ("queryPlan_" <> opIdBase :: Text)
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
        , ( Aeson.Key.fromText (fnPath <> "/ladder")
          , Aeson.object
              [ "get" .= Aeson.object
                  [ "summary" .= ("Ladder diagram for " <> fn.fsName :: Text)
                  , "operationId" .= ("ladder_" <> opIdBase :: Text)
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
-- An evaluation that stops with an error is a 422, as before.
buildComponents :: Aeson.Value
buildComponents = Aeson.object
  [ "schemas" .= Aeson.object
      [ "EvaluationResponse" .= Aeson.object
          [ "description" .= ("An answer, tagged SimpleResponse, TraceResponse or GraphVizResponse, whose contents has the result; or a refusal, tagged Refused, whose contents is the reason the rule declines to answer and the defaults it rests on, with no result." :: Text)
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
                      , "presumed" .= Aeson.object
                          [ "type" .= ("array" :: Text)
                          , "items" .= Aeson.object ["type" .= ("string" :: Text)]
                          , "description" .= ("The defaults the answer rests on" :: Text)
                          ]
                      , "warnings" .= Aeson.object
                          [ "type" .= ("array" :: Text)
                          , "items" .= Aeson.object ["type" .= ("string" :: Text)]
                          , "description" .= ("One entry for each name in the request's arguments that matches no input of the rule: the name is ignored and the answer does not use it. Left out when there is none. With presumption hard such a request is refused instead, and so it is with presumption soft where the request leaves out an input that has a TYPICALLY default. A refusal, whether the rule's or the request's, has no warnings" :: Text)
                          ]
                      ]
                  ]
              , "report" .= reportSchema
              ]
          ]
      , "EvaluationRefusal" .= Aeson.object
          [ "type" .= ("object" :: Text)
          , "required" .= (["tag", "contents"] :: [Text])
          , "properties" .= Aeson.object
              [ "tag" .= stringEnum ["Refused"]
              , "contents" .= Aeson.object
                  [ "type" .= ("object" :: Text)
                  , "required" .= (["tag", "contents", "presumed"] :: [Text])
                  , "properties" .= Aeson.object
                      [ "tag" .= stringEnum ["EvaluatorRefused"]
                      , "contents" .= Aeson.object
                          [ "type" .= ("string" :: Text)
                          , "description" .= ("Why the rule declines to answer, as its author wrote it" :: Text)
                          ]
                      , "presumed" .= Aeson.object
                          [ "type" .= ("array" :: Text)
                          , "items" .= Aeson.object ["type" .= ("string" :: Text)]
                          , "description" .= ("The defaults the refusal rests on, as an answer lists them; empty when it rests on none" :: Text)
                          ]
                      ]
                  ]
              , "report" .= reportSchema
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

-- | The report an evaluation response states it carries.
reportSchema :: Aeson.Value
reportSchema = Aeson.object
  [ "type" .= ("string" :: Text)
  , "enum" .= (["default"] :: [Text])
  , "description" .= ("How a result that is not yet known is shown. Always \"default\" for now: such a result is an error that names every input it needs." :: Text)
  ]

-- | A reference to one of 'buildComponents'' schemas.
schemaRef :: Text -> Aeson.Value
schemaRef name = Aeson.object ["$ref" .= componentPath name]

componentPath :: Text -> Text
componentPath name = "#/components/schemas/" <> name

-- | A string that is one of these.
stringEnum :: [Text] -> Aeson.Value
stringEnum values = Aeson.object ["type" .= ("string" :: Text), "enum" .= values]

-- | The optional @presumption@ field of an evaluation request (T4 of
-- specs/todo/TYPICALLY-ONE-BEHAVIOUR-SPEC.md).
presumptionSchema :: Aeson.Value
presumptionSchema = Aeson.object
  [ "type" .= ("string" :: Text)
  , "enum" .= (["soft", "hard"] :: [Text])
  , "description" .= ("soft (the default): an argument left out takes its default; hard: no default is used for an argument left out, so it is missing; a default a rule takes itself is still used" :: Text)
  ]

-- | Build the request body schema for evaluation endpoints.
-- Always wraps function parameters in an "arguments" key.
evalRequestSchema :: FunctionSummary -> Aeson.Value
evalRequestSchema fn =
  let props = Aeson.KeyMap.fromList
        [ ("arguments", stripNonOpenApiFields $ Aeson.toJSON fn.fsParameters)
        , ("presumption", presumptionSchema)
        ]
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
        , "presumption" .= presumptionSchema
        ]
    , "required" .= (["outcomes", "cases"] :: [Text])
    ]

-- | The 200 response of the batch endpoint, as the ToJSON of 'BatchResponse'
-- and 'OutputCase' in "Types" writes it. Every case has @\@id@ and
-- @\@presumed@; an answered case adds @value@, and @\@warnings@ when it has
-- any, a refused one @\@refused@, an errored one @\@error@, and one a limit
-- stopped @\@error@ and @\@limit@.
batchResponseSchema :: FunctionSummary -> Aeson.Value
batchResponseSchema fn =
  Aeson.object
    [ "type" .= ("object" :: Text)
    , "properties" .= Aeson.object
        [ "cases" .= Aeson.object
            [ "type" .= ("array" :: Text)
            , "description" .= ("One entry per case sent, in the same order" :: Text)
            , "items" .= Aeson.object
                [ "type" .= ("object" :: Text)
                , "properties" .= Aeson.object
                    [ "@id" .= typed "integer" "The case's @id, as sent"
                    , "@presumed" .= Aeson.object
                        [ "type" .= ("array" :: Text)
                        , "items" .= Aeson.object ["type" .= ("string" :: Text)]
                        , "description" .= ("The defaults its answer or refusal rests on. Most entries are inputs the case left out whose defaults were used, by name (a record field by its path); an entry that starts with WITH, such as WITH scaled: rate, is a default the rules themselves took, which no case could supply; one that starts with JSONDECODE, such as JSONDECODE Settings: limit, is a default in a decode the rules made, of JSON written in the rules or of text the case sent. The record is named as it is declared, behind its section heading; a record from an imported file is named without the heading" :: Text)
                        ]
                    , "@warnings" .= Aeson.object
                        [ "type" .= ("array" :: Text)
                        , "items" .= Aeson.object ["type" .= ("string" :: Text)]
                        , "description" .= ("One entry for each name in the case that matches no input of the rule: the name is ignored and the answer does not use it. Only on an answered case, and left out when there is none. With presumption hard such a case is an @error instead, and so it is with presumption soft where the case leaves out an input that has a TYPICALLY default" :: Text)
                        ]
                    , "value" .= Aeson.object
                        [ "description" .= ("The answer, of type " <> fn.fsReturnType <> ". Only on an answered case" :: Text) ]
                    , "@refused" .= typed "string" "The reason the rule gave for refusing to answer. A refused case counts as processed"
                    , "@error" .= typed "string" "Why the case has no answer. Counted in casesIgnored"
                    -- The description of a memory stop was rewritten for smucclaw/l4-ide#1116:
                    -- a request no longer keeps what an earlier one worked out
                    -- (ruled by Meng 2026-11-26, CLEANSLATE).
                    , "@limit" .= Aeson.object
                        [ "type" .= ("string" :: Text)
                        , "enum" .= (["time", "memory"] :: [Text])
                        , "description" .= ("Beside @error when the service stopped the case at a limit: time is --eval-timeout, memory is --max-eval-memory-mb. Sending the case again may give an answer, with a higher limit, or for time when the service is less busy. A memory stop does not depend on what earlier requests worked out, so the same case under the same --max-eval-memory-mb is stopped again; a time stop can differ from one attempt to the next, because the limit is wall-clock. The evaluator's recursion-depth limit is a plain @error, without @limit" :: Text)
                        ]
                    , "@graphviz" .= Aeson.object
                        [ "type" .= ("object" :: Text)
                        , "properties" .= Aeson.object ["dot" .= typed "string" "GraphViz DOT source of the trace"]
                        , "description" .= ("Only on an answered case, with ?trace=full&graphviz=true" :: Text)
                        ]
                    ]
                , "required" .= (["@id", "@presumed"] :: [Text])
                ]
            ]
        , "summary" .= Aeson.object
            [ "type" .= ("object" :: Text)
            , "properties" .= Aeson.object
                [ "casesRead" .= typed "integer" "Cases in the request"
                , "casesProcessed" .= typed "integer" "Cases answered or refused"
                , "casesIgnored" .= typed "integer" "Cases with @error, including those with @limit"
                , "processorDurationSec" .= typed "number" "Not measured: always 0"
                , "processorCasesPerSec" .= typed "number" "Not measured: always 0"
                , "processorQueuedSec" .= typed "number" "Not measured: always 0"
                ]
            ]
        , "report" .= Aeson.object
            [ "type" .= ("string" :: Text)
            , "enum" .= (["default"] :: [Text])
            , "description" .= ("How a result that is not yet known is shown. Always \"default\" for now: such a case is an @error that names every input it needs." :: Text)
            ]
        ]
    , "required" .= (["cases", "summary", "report"] :: [Text])
    ]
 where
  typed :: Text -> Text -> Aeson.Value
  typed t d = Aeson.object ["type" .= t, "description" .= d]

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
