{-# LANGUAGE DataKinds #-}

module Types (
  DeploymentId (..),
  DeploymentState (..),
  UpdateJob (..),
  UpdateJobStatus (..),
  DefaultChange (..),
  DeploymentMetadata (..),
  FunctionSummary (..),
  FileEntry (..),
  RefusedExport (..),
  Visibility (..),
  ValidatedFunction (..),
  Function (..),
  SimpleFunction (..),
  SimpleResponse (..),
  -- * Batch types
  BatchRequest (..),
  BatchResponse (..),
  InputCase (..),
  OutputCase (..),
  CaseOutcome (..),
  OutputSummary (..),
  Outcomes (..),
  OutcomeObject (..),
  OutcomeStyle (..),
  -- * Health
  HealthResponse (..),
  HealthDeploymentCounts (..),
  -- * MCP Tasks extension
  TaskId (..),
  TaskStatus (..),
  TaskState (..),
  -- * Environment
  AppEnv (..),
  BatchSlots (..),
  newBatchSlots,
  AppM,
) where

import Backend.Api (EvalBackend, FnLiteral, LimitHit, Presumption, RunFunction, EvaluatorError (EvaluatorRefused), ResponseWithReason, GraphVizResponse, responseTag)
import Backend.DecisionQueryPlan (CachedDecisionQuery)
import L4.FunctionSchema (Parameters, Parameter)
import L4.Utils.Ratio (fromScientific, numberExpected)
import Backend.Jl4 (CompiledModule, ModuleContext)
import BundleStore (BundleStore)
import Control.Applicative ((<|>))
import Control.Concurrent (getNumCapabilities)
import Control.Concurrent.Async (Async)
import Control.Concurrent.QSem (QSem, newQSem)
import Control.Concurrent.STM (TVar)
import Control.Monad.Trans.Reader (ReaderT)
import Data.Aeson as Aeson
import Data.Aeson.Types (Parser)
import qualified Data.Aeson.Key as Aeson.Key
import qualified Data.Aeson.KeyMap as Aeson.KeyMap
import Data.Fixed (Centi, Fixed, E2)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import qualified Data.Scientific as Scientific
import Data.Text (Text)
import qualified Data.Text as Text
import Data.Time (UTCTime)
import GHC.Generics (Generic)
import Ledger.Kept (KeptReport)
import Ledger.Service (LedgerService)
import Logging (Logger)
import Options (Options (..))
import Servant (FromHttpApiData, Handler, ToHttpApiData)

-- | Unique identifier for a deployment.
newtype DeploymentId = DeploymentId { unDeploymentId :: Text }
  deriving newtype (Eq, Ord, Show, FromJSON, ToJSON, FromHttpApiData, ToHttpApiData)

-- | Runtime state of a deployment.
data DeploymentState
  = DeploymentPending !(Maybe DeploymentMetadata)
  -- ^ Registered but not yet compiled (lazy-load mode).
  -- Carries cached metadata from a previous compilation if available.
  | DeploymentCompiling
  -- ^ Bundle is being compiled in a background thread.
  | DeploymentReady !(Map Text ValidatedFunction) !DeploymentMetadata
  -- ^ Compiled and ready to serve evaluation requests.
  | DeploymentFailed !Text
  -- ^ Compilation failed; the error message is stored.

-- | An asynchronous deploy/update job (POST or PUT). Tracked as its own
-- resource, distinct from the deployment it targets, so polling a job
-- never alters what @GET \/deployments\/{id}@ reports about the live
-- deployment. The live (old) version keeps serving until a job applies.
data UpdateJob = UpdateJob
  { ujDeploymentId :: !Text
  , ujStatus       :: !UpdateJobStatus
  , ujUpdatedAt    :: !UTCTime
  -- ^ Last transition time; used to retention-prune terminal jobs.
  }

data UpdateJobStatus
  = JobCompiling
  -- ^ Bundle is compiling / being compatibility-checked.
  | JobApplied ![RefusedExport] ![DefaultChange] !(Maybe KeptReport)
  -- ^ The new bundle is compiled, compatible, and now the live version. Carries
  -- the @\@export@s the deploy left out, and why (usually none), and the
  -- notices: each published default this upload changed (U2 option B,
  -- 2026-11-17: a changed default is reported, never blocked). Last, the kept
  -- contracts that it put under other rules because the caller insisted.
  | JobRejected !Text ![DefaultChange]
  -- ^ Rejected: breaking change, compile failure, or timeout (reason). A
  -- rejection for a breaking change lists the notices too, so that a caller
  -- fixing the break sees every change in the upload at once; compile failure
  -- and timeout have no new interface to compare, so carry none.
  | JobRefusedForKept !KeptReport ![DefaultChange]
  -- ^ Refused: a contract that is kept would come under other rules, and the
  -- caller did not insist ("Ledger.Kept"). Most are refused when they arrive,
  -- without a job; this one came to it while it compiled.

-- | A published default an upload changes, reported beside the deploy result
-- and never blocking it (U2 option B, bench 2026-11-17). On the wire:
-- @{"kind":"default-changed","function":...,"input":...,"old":...,"new":...}@,
-- the shape the deploy sidebar reads. @input@ is the dotted path of the input
-- (a record field is @cfg.retries@).
data DefaultChange = DefaultChange
  { dcFunction :: !Text
  , dcInput    :: !Text
  , dcOld      :: !Aeson.Value
  , dcNew      :: !Aeson.Value
  }
  deriving stock (Eq, Show)

instance ToJSON DefaultChange where
  toJSON c = Aeson.object
    [ "kind"     .= ("default-changed" :: Text)
    , "function" .= c.dcFunction
    , "input"    .= c.dcInput
    , "old"      .= c.dcOld
    , "new"      .= c.dcNew
    ]

instance FromJSON DefaultChange where
  parseJSON = Aeson.withObject "DefaultChange" $ \o -> do
    kind <- o .: "kind"
    if kind == ("default-changed" :: Text)
      then DefaultChange <$> o .: "function" <*> o .: "input" <*> o .: "old" <*> o .: "new"
      else fail ("unknown notice kind " <> show kind)

-- | Metadata persisted alongside a deployment bundle.
data DeploymentMetadata = DeploymentMetadata
  { metaFunctions :: ![FunctionSummary]
  , metaFiles     :: ![FileEntry]
  -- ^ List of .l4 source files in this deployment with their exports.
  , metaVersion   :: !Text
  -- ^ SHA-256 hex digest of all source contents (sorted by path).
  , metaCreatedAt :: !UTCTime
  , metaDescription :: !(Maybe Text)
  -- ^ Operator-supplied "Intended use" describing what this
  -- deployment is for. Surfaced as OpenAPI @info.description@, in the
  -- @GET /deployments/{id}@ metadata, and as MCP @initialize@ instructions.
  -- Set at deploy time (not derived from sources) and preserved across
  -- source-only redeploys.
  , metaServiceVersion :: !Text
  -- ^ The jl4-service build version (e.g. "1.5.79") this deployment was last
  -- deployed with. Empty when unknown (e.g. metadata predating versioning).
  , metaDeploymentVersion :: !Text
  -- ^ Human-facing deployment version @MAJOR.BREAKING.RUNNING@ (e.g. "1.0.0"):
  -- MAJOR = the service major; BREAKING = count of breaking interface changes
  -- ever applied; RUNNING = monotonic count of applied deploys. Stored as a
  -- single string — the BREAKING/RUNNING counters are parsed back out of it at
  -- the next deploy and bumped (string-edited), so there are no separate
  -- counter fields to keep in sync. Empty when unknown.
  , metaRefusedExports :: ![RefusedExport]
  -- ^ The @\@export@s that the export check refuses, which the deployment
  -- serves without. One refused export no longer refuses its file: the rest
  -- of the file deploys (Meng, DEADWOOD, 2026-11-24). Empty for most
  -- deployments, and for metadata written before the field existed.
  }
  deriving stock (Show, Generic)

instance ToJSON DeploymentMetadata where
  toJSON dm = Aeson.object $
    [ "version"   .= dm.metaVersion
    , "createdAt" .= dm.metaCreatedAt
    ] <> (if null dm.metaFunctions then [] else ["functions" .= dm.metaFunctions])
      <> (if null dm.metaFiles then [] else ["files" .= dm.metaFiles])
      <> maybe [] (\d -> ["description" .= d]) dm.metaDescription
      <> (if Text.null dm.metaServiceVersion then []
            else ["serviceVersion" .= dm.metaServiceVersion])
      <> (if Text.null dm.metaDeploymentVersion then []
            else ["deploymentVersion" .= dm.metaDeploymentVersion])
      <> (if null dm.metaRefusedExports then []
            else ["refusedExports" .= dm.metaRefusedExports])

instance FromJSON DeploymentMetadata where
  parseJSON = Aeson.withObject "DeploymentMetadata" $ \o ->
    DeploymentMetadata
      <$> (o .: "functions"  <|> o .: "metaFunctions")
      <*> (o .:? "files" .!= [] <|> o .:? "metaFiles" .!= [])
      <*> (o .: "version"    <|> o .: "metaVersion")
      <*> (o .: "createdAt"  <|> o .: "metaCreatedAt")
      <*> (o .:? "description" <|> o .:? "metaDescription")
      <*> o .:? "serviceVersion" .!= ""
      <*> o .:? "deploymentVersion" .!= ""
      <*> o .:? "refusedExports" .!= []

-- | An @\@export@ that the deploy left out, because the export check refuses
-- it ('L4.Export.checkExports'): an input or the result cannot be sent as JSON,
-- or it reaches an ASSUME that the service cannot give it, or any other refusal
-- of the check. Its reasons are the words the editor and @l4 check@ show for it.
data RefusedExport = RefusedExport
  { reName    :: !Text
  -- ^ The name the export would have been published under.
  , reFile    :: !Text
  -- ^ Relative path of the file it is written in.
  , reReasons :: ![Text]
  -- ^ One line per refusal (an export can be refused for several inputs).
  , reNameServed :: !Bool
  -- ^ The deployment also serves an @export whose name matches this one (the
  -- same name, or one that sanitizes the same, in this file or another), so
  -- a call by this name is answered, by that one. A client must not
  -- read the entry as "this name cannot be called".
  }
  deriving stock (Show, Eq, Generic)

instance ToJSON RefusedExport where
  -- @file@ is left out when it is empty, which is how a response hides it
  -- from a caller that may not see files; @nameServed@ only when it is true.
  toJSON r = Aeson.object $
    [ "name"    .= r.reName ]
    <> [ "file" .= r.reFile | not (Text.null r.reFile) ]
    <> [ "reasons" .= r.reReasons ]
    <> [ "nameServed" .= True | r.reNameServed ]

instance FromJSON RefusedExport where
  parseJSON = Aeson.withObject "RefusedExport" $ \o ->
    RefusedExport
      <$> o .: "name"
      <*> o .:? "file" .!= ""
      <*> o .:? "reasons" .!= []
      <*> o .:? "nameServed" .!= False

-- | Summary of a single exported function within a deployment.
data FunctionSummary = FunctionSummary
  { fsName        :: !Text
  , fsDescription :: !Text
  , fsParameters  :: !Parameters
  , fsReturnType  :: !Text
  -- ^ Display name of the return type (e.g. "BOOLEAN", "NUMBER").
  , fsReturnSchema :: !(Maybe Parameter)
  -- ^ Structured JSON Schema of the return type, with x-l4-type annotations
  -- on each record/enum node. Computed at compile time and persisted in the
  -- metadata cache so read endpoints (incl. the per-function schema) can be served without recompiling. 'Nothing'
  -- only when the return type has no structured schema.
  , fsSection     :: !(Maybe Text)
  -- ^ L4 section header (§§) this function belongs to.
  , fsSourceFile  :: !(Maybe Text)
  -- ^ Relative path of the source file this function was exported from.
  -- 'Maybe' for backward compatibility with cached metadata.
  }
  deriving stock (Show, Generic)

instance ToJSON FunctionSummary where
  toJSON fs = Aeson.object $
    [ "name"        .= fs.fsName
    , "description" .= fs.fsDescription
    , "parameters"  .= fs.fsParameters
    , "returnType"  .= fs.fsReturnType
    , "section"     .= fs.fsSection
    ] <> maybe [] (\rs -> ["returnSchema" .= rs]) fs.fsReturnSchema

instance FromJSON FunctionSummary where
  parseJSON = Aeson.withObject "FunctionSummary" $ \o -> do
    name         <- o .: "name"        <|> o .: "fsName"
    description  <- o .: "description" <|> o .: "fsDescription"
    parameters   <- o .: "parameters"  <|> o .: "fsParameters"
    returnType   <- o .: "returnType"  <|> o .: "fsReturnType"
    returnSchema <- o .:? "returnSchema"
    section      <- o .:? "section"    <|> o .:? "fsSection"
    -- A cache written before contract rules were refused may hold an
    -- "isDeontic" key; it is ignored.
    sourceFile   <- o .:? "sourceFile" <|> o .:? "fsSourceFile"
    pure FunctionSummary
      { fsName         = name
      , fsDescription  = description
      , fsParameters   = parameters
      , fsReturnType   = returnType
      , fsReturnSchema = returnSchema
      , fsSection      = section
      , fsSourceFile   = sourceFile
      }

-- | A source file entry within a deployment.
data FileEntry = FileEntry
  { fePath    :: !Text    -- ^ Relative path (e.g. "rules/main.l4")
  , feExports :: ![Text]  -- ^ Exported function names from this file
  }
  deriving stock (Show, Generic)

instance ToJSON FileEntry where
  toJSON fe = Aeson.object
    [ "path"    .= fe.fePath
    , "exports" .= fe.feExports
    ]

instance FromJSON FileEntry where
  parseJSON = Aeson.withObject "FileEntry" $ \o ->
    FileEntry
      <$> o .: "path"
      <*> o .:? "exports" .!= []

-- | Visibility flags controlling what information to include in responses.
-- Driven by request headers X-Include-Functions / X-Include-Files.
-- Both default to True when headers are absent (backward compat, local dev).
data Visibility = Visibility
  { showFunctions :: !Bool
  , showFiles     :: !Bool
  , showEvaluate  :: !Bool
  , callerParty   :: !(Maybe Text)
  -- ^ The party the caller says it is, from the proxy-set header
  -- @X-L4-Party@ (OPERATIONAL-LOWERING-SPEC D-O13). A claim and not an
  -- authentication; it scopes the ledger's MCP write tools and nothing
  -- else. 'Nothing' when the header is absent or empty.
  }
  deriving stock (Show, Eq)

-- | A compiled and ready-to-evaluate function.
-- Note: fnSourceText and fnModuleContext are shared across all functions from
-- the same source file (GHC shares heap pointers). They are NOT duplicated.
data ValidatedFunction = ValidatedFunction
  { fnImpl                :: !Function
  , fnEvaluator           :: !(Map EvalBackend RunFunction)
  , fnCompiled            :: !(Maybe CompiledModule)
  , fnSourceText          :: !Text
  -- ^ Original source text of the file this function was compiled from.
  -- Shared across all functions from the same file.
  , fnModuleContext       :: !ModuleContext
  -- ^ Module context (all imported file contents) for IMPORT resolution.
  -- Shared across all functions from the same deployment.
  , fnDecisionQueryCache  :: !(Maybe CachedDecisionQuery)
  }

-- | Lightweight function listing (name + description only).
data SimpleFunction = SimpleFunction
  { simpleName :: !Text
  , simpleDescription :: !Text
  }
  deriving stock (Show, Read, Ord, Eq, Generic)

instance ToJSON SimpleFunction where
  toJSON (SimpleFunction n desc) =
    Aeson.object
      [ "type" .= Aeson.String "function"
      , "function"
          .= Aeson.object
            [ "name" .= Aeson.String n
            , "description" .= Aeson.String desc
            ]
      ]

instance FromJSON SimpleFunction where
  parseJSON = Aeson.withObject "Function" $ \o -> do
    "function" :: Text <- o .: "type"
    props <- o .: "function"
    Aeson.withObject
      "function body"
      ( \p -> do
          SimpleFunction
            <$> p .: "name"
            <*> p .: "description"
      )
      props

-- | Full function description including parameter schema.
data Function = Function
  { name                  :: !Text
  , description           :: !Text
  , parameters            :: !Parameters
  , supportedEvalBackend  :: [EvalBackend]
  , returnType            :: !Text
  -- ^ Display name of the return type (e.g. "BOOLEAN", "NUMBER").
  , returnSchema          :: !(Maybe Parameter)
  -- ^ Structured JSON Schema of the return type, with x-l4-type annotations
  -- on each record/enum node. In-memory only — used by the function-schema
  -- endpoint so chat clients can render results back into L4 syntax.
  }
  deriving stock (Show, Read, Ord, Eq, Generic)

instance ToJSON Function where
  toJSON fn =
    Aeson.object
      [ "type" .= Aeson.String "function"
      , "function"
          .= Aeson.object
            ([ "name" .= Aeson.String fn.name
            , "description" .= Aeson.String fn.description
            , "parameters" .= fn.parameters
            , "supportedBackends" .= fn.supportedEvalBackend
            , "returnType" .= fn.returnType
            ] <>
            maybe [] (\rs -> ["returnSchema" .= rs]) fn.returnSchema)
      ]

instance FromJSON Function where
  parseJSON = Aeson.withObject "Function" $ \o -> do
    fnType <- o .: "type"
    case fnType :: Text of
      "function" -> pure ()
      e -> fail $ "Expected \"function\" but got " <> Text.unpack e
    props <- o .: "function"
    Aeson.withObject
      "function body"
      ( \p -> do
          Function
            <$> p .: "name"
            <*> p .: "description"
            <*> p .: "parameters"
            <*> p .: "supportedBackends"
            <*> p .:? "returnType" .!= "unknown"
            <*> p .:? "returnSchema"
      )
      props

-- | Evaluation response: either a result with reasoning, or an error.
-- Tags reflect content: SimpleResponse (result only), TraceResponse
-- (result + reasoning), GraphVizResponse (result + reasoning + graphviz).
-- A refusal is tagged Refused, not Error: the rules declined to answer, which
-- is how they answer that case, so it is not an error of the call (ruled
-- 2026-11-02, on #762). 'SimpleError' still holds it, as 'EvaluatorRefused'.
data SimpleResponse
  = SimpleResponse !ResponseWithReason
  | SimpleError !EvaluatorError
  deriving stock (Show, Read, Ord, Eq, Generic)

-- | Every evaluation response states the report it carries
-- (UNKNOWN-EVALUATION-SPEC §4.7.4, U7b): how a result that is not yet known
-- is shown. Until build step 6 adds the others, it is always the default
-- report, which shows one as the "I needed to know the value of …" error.
instance ToJSON SimpleResponse where
  toJSON (SimpleError err) = Aeson.object
    [ "tag" .= (case err of EvaluatorRefused _ _ -> "Refused"; _ -> "Error" :: Text)
    , "contents" .= err
    , "report" .= defaultReportName
    ]
  toJSON (SimpleResponse rwr) = Aeson.object
    [ "tag" .= tag
    , "contents" .= rwr
    , "report" .= defaultReportName
    ]
   where
    tag :: Text
    tag = responseTag rwr

-- | The name of the default report (UNKNOWN-EVALUATION-SPEC §4.7.4).
defaultReportName :: Text
defaultReportName = "default"

instance FromJSON SimpleResponse where
  parseJSON = Aeson.withObject "SimpleResponse" $ \o -> do
    tag <- o .:? "tag" :: Parser (Maybe Text)
    case tag of
      Just "Error" -> SimpleError <$> o .: "contents"
      Just "Refused" -> SimpleError <$> o .: "contents"
      _ -> SimpleResponse <$> o .: "contents"

-- ----------------------------------------------------------------------------
-- Batch types
-- ----------------------------------------------------------------------------

type Id = Int

data BatchRequest = BatchRequest
  { outcomes :: [Outcomes]
  , cases :: [InputCase]
  , presumption :: Maybe Presumption
    -- ^ T4's switch, for every case; absent means @"soft"@
  }
  deriving stock (Show, Eq, Ord)

data Outcomes
  = OutcomeAttribute Text
  | OutcomePropertyObject OutcomeObject
  deriving stock (Show, Eq, Ord)

data OutcomeObject = OutcomeObject
  { id :: Text
  , showSilent :: Maybe Bool
  , showInvisible :: Maybe Bool
  , resolveIndecisionRelationships :: Maybe Bool
  , knownOutcomeStyle :: Maybe OutcomeStyle
  , unknownOutcomeStyle :: Maybe OutcomeStyle
  }
  deriving stock (Show, Eq, Ord)

data OutcomeStyle
  = ValueOnly
  | DecisionReport
  | BaseAttributes
  deriving stock (Show, Ord, Eq, Enum, Bounded)

data InputCase = InputCase
  { id :: Id
  , attributes :: Map Text FnLiteral
  }
  deriving stock (Show, Eq, Ord)

data OutputCase = OutputCase
  { id :: Id
  , attributes :: Map Text FnLiteral
  , graphviz :: Maybe GraphVizResponse
  , presumed :: [Text]
    -- ^ the case's @presumed@ list ('Backend.Api.ResponseWithReason'), as @\@presumed@
  , warnings :: [Text]
    -- ^ the case's @warnings@ list ('Backend.Api.ResponseWithReason'), as
    -- @\@warnings@, left out of the JSON when empty (legalese\/l4-ide#1390).
    -- A refused or errored case has none.
  , outcome :: CaseOutcome
    -- ^ whether the case was answered; a refusal as @\@refused@, an error as
    -- @\@error@, and an error that is a limit hit as @\@error@ and @\@limit@
  }
  deriving stock (Show, Eq, Ord)

-- | How one case of the batch endpoint ended. A refused or errored case is
-- still returned, with its reason, rather than only counted.
data CaseOutcome
  = CaseAnswered
  | CaseRefused Text
  | CaseErrored Text
  | CaseLimited LimitHit Text
    -- ^ errored because a limit stopped it, which a retry with a higher
    -- limit or on a less busy service might not repeat
  deriving stock (Show, Eq, Ord)

data BatchResponse = BatchResponse
  { cases :: [OutputCase]
  , summary :: OutputSummary
  }
  deriving stock (Show, Eq, Ord)

data OutputSummary = OutputSummary
  { casesRead :: Int
  , casesProcessed :: Int
  , casesIgnored :: Int
  , processorDurationSec :: Fixed E2
  , casesPerSec :: Fixed E2
  , processorQueuedSec :: Fixed E2
  }
  deriving stock (Show, Eq, Ord)

-- ----------------------------------------------------------------------------
-- Batch JSON instances
-- ----------------------------------------------------------------------------

instance FromJSON OutcomeStyle where
  parseJSON = Aeson.withText "OutcomeStyle" $ \case
    "value-only" -> pure ValueOnly
    "decision-report" -> pure DecisionReport
    "base-attributes" -> pure BaseAttributes
    val -> fail $ "Unknown OutcomeStyle: " <> Text.unpack val

instance ToJSON OutcomeStyle where
  toJSON = \case
    ValueOnly -> Aeson.String "value-only"
    DecisionReport -> Aeson.String "decision-report"
    BaseAttributes -> Aeson.String "base-attributes"

instance FromJSON Outcomes where
  parseJSON (Aeson.String t) = pure (OutcomeAttribute t)
  parseJSON v = Aeson.withObject "Outcomes" (\o ->
    OutcomePropertyObject <$> (OutcomeObject
      <$> o .: "@id"
      <*> o .:? "showSilent"
      <*> o .:? "showInvisible"
      <*> o .:? "resolveIndecisionRelationships"
      <*> o .:? "knownOutcomeStyle"
      <*> o .:? "unknownOutcomeStyle")) v

instance ToJSON Outcomes where
  toJSON (OutcomeAttribute t) = Aeson.String t
  toJSON (OutcomePropertyObject o) =
    Aeson.object
      [ "@id" .= o.id
      , "showSilent" .= o.showSilent
      , "showInvisible" .= o.showInvisible
      , "resolveIndecisionRelationships" .= o.resolveIndecisionRelationships
      , "knownOutcomeStyle" .= o.knownOutcomeStyle
      , "unknownOutcomeStyle" .= o.unknownOutcomeStyle
      ]

instance FromJSON InputCase where
  parseJSON = Aeson.withObject "InputCase" $ \o -> do
    caseId <- o .: "@id"
    let attrs = Aeson.KeyMap.toMapText $ Aeson.KeyMap.delete "@id" (Aeson.KeyMap.map id o)
    parsedAttrs <- traverse parseFnLiteral attrs
    pure $ InputCase caseId parsedAttrs
   where
    parseFnLiteral :: Aeson.Value -> Parser FnLiteral
    parseFnLiteral = parseJSON

instance ToJSON InputCase where
  toJSON ic =
    Aeson.object $
      [ "@id" .= ic.id
      ] <> [(Aeson.Key.fromText k, Aeson.toJSON v) | (k, v) <- Map.toList ic.attributes]

instance FromJSON BatchRequest where
  parseJSON = Aeson.withObject "BatchRequest" $ \o ->
    BatchRequest
      <$> o .: "outcomes"
      <*> o .: "cases"
      <*> o .:? "presumption"

instance ToJSON BatchRequest where
  toJSON br =
    Aeson.object
      ( [ "outcomes" .= br.outcomes
        , "cases" .= br.cases
        ]
        <> maybe [] (\p -> ["presumption" .= p]) br.presumption
      )

instance FromJSON OutputCase where
  parseJSON = Aeson.withObject "OutputCase" $ \o -> do
    caseId <- o .: "@id"
    graphvizVal <- o .:? "@graphviz"
    presumedVal <- o .:? "@presumed" .!= []
    warningsVal <- o .:? "@warnings" .!= []
    refusedVal <- o .:? "@refused"
    errorVal <- o .:? "@error"
    limitVal <- o .:? "@limit"
    let attrs = Aeson.KeyMap.toMapText $
          Aeson.KeyMap.delete "@limit" $
          Aeson.KeyMap.delete "@error" $
          Aeson.KeyMap.delete "@refused" $
          Aeson.KeyMap.delete "@warnings" $
          Aeson.KeyMap.delete "@presumed" $
          Aeson.KeyMap.delete "@graphviz" $
          Aeson.KeyMap.delete "@id" (Aeson.KeyMap.map id o)
        outcomeVal = case (refusedVal, errorVal, limitVal) of
          (Just r, _, _)             -> CaseRefused r
          (Nothing, Just e, Just l)  -> CaseLimited l e
          (Nothing, Just e, Nothing) -> CaseErrored e
          _                          -> CaseAnswered
    parsedAttrs <- traverse parseJSON attrs
    pure $ OutputCase caseId parsedAttrs graphvizVal presumedVal warningsVal outcomeVal

instance ToJSON OutputCase where
  toJSON oc =
    Aeson.object $
      [ "@id" .= oc.id
      , "@presumed" .= oc.presumed
      ] <> maybe [] (\gv -> ["@graphviz" .= gv]) oc.graphviz
        <> (if null oc.warnings then [] else ["@warnings" .= oc.warnings])
        <> case oc.outcome of
             CaseAnswered  -> []
             CaseRefused r -> ["@refused" .= r]
             CaseErrored e -> ["@error" .= e]
             CaseLimited l e -> ["@error" .= e, "@limit" .= l]
        <> [(Aeson.Key.fromText k, Aeson.toJSON v) | (k, v) <- Map.toList oc.attributes]

instance FromJSON OutputSummary where
  parseJSON = Aeson.withObject "OutputSummary" $ \o ->
    OutputSummary
      <$> o .: "casesRead"
      <*> o .: "casesProcessed"
      <*> o .: "casesIgnored"
      <*> (o .: "processorDurationSec" >>= toFixed)
      <*> (o .: "processorCasesPerSec" >>= toFixed)
      <*> (o .: "processorQueuedSec" >>= toFixed)
   where
    toFixed :: Scientific.Scientific -> Parser Centi
    toFixed = maybe (fail (Text.unpack numberExpected)) (pure . fromRational) . fromScientific

instance ToJSON OutputSummary where
  toJSON os =
    Aeson.object
      [ "casesRead" .= os.casesRead
      , "casesProcessed" .= os.casesProcessed
      , "casesIgnored" .= os.casesIgnored
      , "processorDurationSec" .= toSci os.processorDurationSec
      , "processorCasesPerSec" .= toSci os.casesPerSec
      , "processorQueuedSec" .= toSci os.processorQueuedSec
      ]
   where
    toSci :: Centi -> Scientific.Scientific
    toSci = realToFrac

instance FromJSON BatchResponse where
  parseJSON = Aeson.withObject "BatchResponse" $ \o ->
    BatchResponse
      <$> o .: "cases"
      <*> o .: "summary"

instance ToJSON BatchResponse where
  toJSON br =
    Aeson.object
      [ "cases" .= br.cases
      , "summary" .= br.summary
      , "report" .= defaultReportName
      ]

-- ----------------------------------------------------------------------------
-- MCP Tasks extension types (2026-07-28 RC)
-- ----------------------------------------------------------------------------

-- | Opaque identifier for an MCP task.
newtype TaskId = TaskId { unTaskId :: Text }
  deriving newtype (Eq, Ord, Show, FromJSON, ToJSON)

-- | Status of an MCP task in its lifecycle.
data TaskStatus
  = TaskPending    -- ^ Not yet running (e.g. waiting for compilation to finish).
  | TaskWorking    -- ^ Active work (evaluation in progress).
  | TaskCompleted  -- ^ Finished successfully; 'tsResult' carries the @tools/call@ result.
  | TaskFailed     -- ^ Terminal error; 'tsError' carries the message.
  | TaskCancelled  -- ^ Cancelled by the client via @tasks/cancel@.
  deriving stock (Eq, Show)

instance ToJSON TaskStatus where
  toJSON = Aeson.String . taskStatusText

taskStatusText :: TaskStatus -> Text
taskStatusText = \case
  TaskPending -> "pending"
  TaskWorking -> "working"
  TaskCompleted -> "completed"
  TaskFailed -> "failed"
  TaskCancelled -> "cancelled"

-- | Runtime state for an MCP task. The 'tsAsync' handle is retained so
-- @tasks/cancel@ can abort in-flight work. Tasks past 'tsTtlSeconds' from
-- 'tsCreatedAt' are reaped by a background sweeper.
data TaskState = TaskState
  { tsStatus     :: !TaskStatus
  , tsResult     :: !(Maybe Aeson.Value)
  -- ^ The eventual MCP @tools/call@ result content (already structured
  -- as @{ content: [...], isError? }@). 'Just' iff status is 'TaskCompleted'.
  , tsError      :: !(Maybe Text)
  , tsCreatedAt  :: !UTCTime
  , tsTtlSeconds :: !Int
  , tsAsync      :: !(Maybe (Async ()))
  }

-- | Shared application environment threaded through all handlers.
data AppEnv = MkAppEnv
  { deploymentRegistry :: TVar (Map DeploymentId DeploymentState)
  , updateJobs         :: TVar (Map Text UpdateJob)
  -- ^ Async deploy/update jobs, keyed by a freshly-minted job id and
  -- polled via @GET \/deployments\/{id}\/updates\/{updateId}@. Separate
  -- from 'deploymentRegistry': a job's progress/failure never changes
  -- what the live deployment reports.
  , bundleStore        :: BundleStore
  , serverName         :: Maybe Text
  , logger             :: Logger
  , options            :: Options.Options
  , mcpTasks           :: TVar (Map TaskId TaskState)
  -- ^ MCP @tools/call@ tasks (2026-07-28 Tasks extension). Keyed by an
  -- opaque task id. Lifetime is per-process.
  , batchSlots         :: BatchSlots
  -- ^ How many batch cases may run at once, across every batch in flight.
  , ledger             :: Maybe LedgerService
  -- ^ The instance ledger (OPERATIONAL-LOWERING-SPEC §9 WPO3), written
  -- only by its own routes ("Ledger") and read besides only by its own MCP
  -- tool ("Ledger.Mcp"). 'Nothing' when the service runs without one, as
  -- most tests do: the decision routes and the decision tools never read
  -- it.
  }

-- | The batch slots: one per capability ('newBatchSlots'), shared by every
-- batch case of every request. A case holds a slot while it runs, and its
-- clock starts once it has one. Shared by the whole process, not made per
-- request: with one set per request, four batches of two cases on two cores
-- ran eight cases at once, and every case ran past a limit it met alone
-- (2026-10-02). Single evaluations and MCP calls do not take a slot, so they
-- never queue behind a batch.
data BatchSlots = BatchSlots
  { shared :: QSem
  , count  :: Int
    -- ^ how many units 'shared' was made with. A QSem's count cannot be read
    -- back, and the batch handler needs it to size each request's own bound.
  }

newBatchSlots :: IO BatchSlots
newBatchSlots = do
  n <- getNumCapabilities
  sem <- newQSem n
  pure BatchSlots { shared = sem, count = n }

-- | The handler monad for all Servant routes.
type AppM = ReaderT AppEnv Handler

-- ----------------------------------------------------------------------------
-- Health endpoint types
-- ----------------------------------------------------------------------------

-- | Response for GET /health.
data HealthResponse = HealthResponse
  { hrStatus        :: !Text
  , hrDeployments   :: !HealthDeploymentCounts
  , hrInstanceToken :: !(Maybe Text)
  -- ^ Opaque token for process identity verification by the caller.
  , hrVersion       :: !Text
  -- ^ The jl4-service build version (e.g. "1.5.79"), baked in at compile time.
  -- Lets a caller report the running service version directly rather
  -- than inferring it from the configured binary release URL.
  }
  deriving stock (Show, Generic)

instance ToJSON HealthResponse where
  toJSON hr =
    Aeson.object $
      [ "status" .= hr.hrStatus
      , "deployments" .= hr.hrDeployments
      , "version" .= hr.hrVersion
      ]
      <> maybe [] (\t -> ["instanceToken" .= t]) hr.hrInstanceToken

instance FromJSON HealthResponse where
  parseJSON = Aeson.withObject "HealthResponse" $ \o ->
    HealthResponse
      <$> o .: "status"
      <*> o .: "deployments"
      <*> o .:? "instanceToken"
      <*> o .:? "version" .!= ""

-- | Deployment counts in health response.
data HealthDeploymentCounts = HealthDeploymentCounts
  { hdTotal     :: !Int
  , hdReady     :: !Int
  , hdPending   :: !Int
  , hdCompiling :: !Int
  , hdFailed    :: !Int
  }
  deriving stock (Show, Generic)

instance ToJSON HealthDeploymentCounts where
  toJSON hd =
    Aeson.object
      [ "total" .= hd.hdTotal
      , "ready" .= hd.hdReady
      , "pending" .= hd.hdPending
      , "compiling" .= hd.hdCompiling
      , "failed" .= hd.hdFailed
      ]

instance FromJSON HealthDeploymentCounts where
  parseJSON = Aeson.withObject "HealthDeploymentCounts" $ \o ->
    HealthDeploymentCounts
      <$> o .: "total"
      <*> o .: "ready"
      <*> o .:? "pending" .!= 0
      <*> o .: "compiling"
      <*> o .: "failed"

