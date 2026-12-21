{-# LANGUAGE DataKinds #-}

{-| Custom extensions to the LSP and payload types for JL4
  See also 
  - @ts-shared/jl4-client-rpc/custom-protocol.ts@ for RPC-related TS types
  - @ts-shared/viz-expr/eval-on-backend.ts@ for the params/response payload TS types
-}
module LSP.L4.Viz.CustomProtocol where

import qualified Base.Text as T
import Data.Aeson (FromJSON(..), ToJSON(..), object, (.:), (.:?), (.!=), (.=), withObject)
import qualified Data.Aeson as Aeson
import Data.Map (Map)
import GHC.Generics (Generic, Generically (..))
import L4.Parser.SrcSpan (SrcPos)
import Data.Proxy (Proxy(..))
import GHC.TypeLits  (Symbol, KnownSymbol, symbolVal)
import Language.LSP.Protocol.Types as LSP
import LSP.L4.Viz.VizExpr as V
import GHC.Records (HasField)

------------------------------------------------------
-- l4/evalApp Request Params and Response Payload
------------------------------------------------------

-- | Payload / params for EvalAppRequest
data EvalAppRequestParams = EvalAppRequestParams
  { appExpr  :: V.ID
    {- | I don't want to bother defining a BoolValue just for this;
        can be cleaned up in the future.
        Also, prob better to make the @args@ UBoolLit exprs or smtg
    -}
  , args     :: [V.UBoolValue]
  , verDocId :: LSP.VersionedTextDocumentIdentifier
  , rule     :: Maybe T.Text
    -- ^ in a rule's own tab, the rule ('RuleLadderRequestParams'); else the
    -- decision graph's
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

-- | l4/evalApp response payload
newtype EvalAppResult = EvalAppResult
  { value :: V.UBoolValue }
  deriving stock (Eq, Show)

instance ToJSON EvalAppResult where
  toJSON (EvalAppResult val) = object [
    "$type" .= ("EvalAppResult" :: T.Text),
    "value" .= val
    ]

instance FromJSON EvalAppResult where
  parseJSON = withObject "EvalAppResult" $ \obj -> do
    typeTag <- obj .: "$type"
    if typeTag == ("EvalAppResult" :: T.Text)
      then EvalAppResult <$> obj .: "value"
      else fail $ "Expected $type field to be 'EvalAppResult' but got: " <> T.unpack typeTag

------------------------------------------------------
-- l4/inlineExprs Request Params and Response Payload
------------------------------------------------------

-- | Payload / params for InlineExprsRequest
data InlineExprsRequestParams = InlineExprsRequestParams
  { uniques  :: [Int]
  , verDocId :: LSP.VersionedTextDocumentIdentifier
  , rule     :: Maybe T.Text
    -- ^ as 'EvalAppRequestParams' has it
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

newtype InlineExprsResult = MkInlineExprsResult RenderAsLadderInfo
  deriving stock (Eq, Show, Generic)
  deriving newtype (FromJSON, ToJSON)

------------------------------------------------------
-- l4/queryPlan Request Params
------------------------------------------------------

-- | Payload / params for QueryPlanRequest.
--   The response uses 'L4.Decision.QueryPlan.QueryPlanResponse' directly.
data QueryPlanRequestParams = QueryPlanRequestParams
  { fnName   :: T.Text
  , bindings :: Map T.Text Bool
  , verDocId :: LSP.VersionedTextDocumentIdentifier
  , rule     :: Maybe T.Text
    -- ^ as 'EvalAppRequestParams' has it
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

------------------------------------------------------
-- l4/ask Request Params
------------------------------------------------------

-- | The Interview, by a rule's inputs: the rule (where it starts, and its name), the
-- values given so far (by input name, a record's fields by name) and the
-- answers to the boxes asked as they are drawn (by atomId).
data AskRequestParams = AskRequestParams
  { fnName   :: T.Text
  , verDocId :: LSP.VersionedTextDocumentIdentifier
  , srcPos   :: SrcPos
  , values   :: Aeson.Object
  , answers  :: Map T.Text Bool
  }
  deriving stock (Eq, Show, Generic)

instance FromJSON AskRequestParams where
  parseJSON = withObject "AskRequestParams" \ o -> do
    fnName <- o .: "fnName"
    verDocId <- o .: "verDocId"
    Generically srcPos <- o .: "srcPos"
    values <- o .:? "values" .!= mempty
    answers <- o .:? "answers" .!= mempty
    pure AskRequestParams {fnName, verDocId, srcPos, values, answers}

------------------------------------------------------
-- l4/ruleLadder Request Params
------------------------------------------------------

-- | A rule's decision graph, for a tab of its own. Opened from a call drawn
-- open in a decision graph: the graph's document, the call's box ('call'),
-- and the graph's rule if it is itself in a tab of its own ('rule'). Drawn
-- again after an edit: the rule's own document and its name as drawn
-- ('name').
data RuleLadderRequestParams = RuleLadderRequestParams
  { verDocId :: LSP.VersionedTextDocumentIdentifier
  , call     :: Maybe Int
  , rule     :: Maybe T.Text
  , name     :: Maybe T.Text
  , simplify :: Bool
  }
  deriving stock (Eq, Show, Generic)

instance FromJSON RuleLadderRequestParams where
  parseJSON = withObject "RuleLadderRequestParams" \ o ->
    RuleLadderRequestParams
      <$> o .: "verDocId"
      <*> o .:? "call"
      <*> o .:? "rule"
      <*> o .:? "name"
      <*> o .:? "simplify" .!= False

------------------------------------------------------
-- l4/exportDocument and l4/exportPlan Request Params
------------------------------------------------------

-- | Params for the deterministic document export. All fields except
-- @verDocId@ are optional and default sensibly.
data ExportDocumentParams = ExportDocumentParams
  { verDocId       :: LSP.VersionedTextDocumentIdentifier
  , format         :: T.Text   -- ^ "html" (default) | "text" | "akn" | "json"
  , includeUnused  :: Bool     -- ^ render unreachable imported material too
  , numberSections :: Bool
  , numberClauses  :: Bool
  , toc            :: Bool     -- ^ prepend a table of contents (HTML)
  , excludeModules :: [T.Text] -- ^ module URIs to exclude (deselected imports)
  , lang           :: Maybe T.Text -- ^ the language to render, as tagged in the file; the module's own when absent
  }
  deriving stock (Eq, Show, Generic)

instance ToJSON ExportDocumentParams where
  toJSON p = object
    [ "verDocId" .= p.verDocId
    , "format" .= p.format
    , "includeUnused" .= p.includeUnused
    , "numberSections" .= p.numberSections
    , "numberClauses" .= p.numberClauses
    , "toc" .= p.toc
    , "excludeModules" .= p.excludeModules
    , "lang" .= p.lang
    ]

instance FromJSON ExportDocumentParams where
  parseJSON = withObject "ExportDocumentParams" $ \o ->
    ExportDocumentParams
      <$> o .:  "verDocId"
      <*> o .:? "format"         .!= "html"
      <*> o .:? "includeUnused"  .!= False
      <*> o .:? "numberSections" .!= False
      <*> o .:? "numberClauses"  .!= False
      <*> o .:? "toc"            .!= False
      <*> o .:? "excludeModules" .!= []
      <*> o .:? "lang"

-- | Params for the export plan (imports/rules tree + reachability).
newtype ExportPlanParams = ExportPlanParams
  { verDocId :: LSP.VersionedTextDocumentIdentifier
  }
  deriving stock (Eq, Show, Generic)

instance ToJSON ExportPlanParams where
  toJSON p = object ["verDocId" .= p.verDocId]

instance FromJSON ExportPlanParams where
  parseJSON = withObject "ExportPlanParams" $ \o ->
    ExportPlanParams <$> o .: "verDocId"

-- | Params for the Ontology view: the file's types and actors.
newtype OntologyParams = OntologyParams
  { verDocId :: LSP.VersionedTextDocumentIdentifier
  }
  deriving stock (Eq, Show, Generic)

instance ToJSON OntologyParams where
  toJSON p = object ["verDocId" .= p.verDocId]

instance FromJSON OntologyParams where
  parseJSON = withObject "OntologyParams" $ \o ->
    OntologyParams <$> o .: "verDocId"

------------------------------------------------------
--  Custom methods for LSP
------------------------------------------------------

type EvalAppMethodName :: Symbol
type EvalAppMethodName = "l4/evalApp"

type InlineExprsMethodName :: Symbol
type InlineExprsMethodName = "l4/inlineExprs"

type QueryPlanMethodName :: Symbol
type QueryPlanMethodName = "l4/queryPlan"

type AskMethodName :: Symbol
type AskMethodName = "l4/ask"

type RuleLadderMethodName :: Symbol
type RuleLadderMethodName = "l4/ruleLadder"

type ExportDocumentMethodName :: Symbol
type ExportDocumentMethodName = "l4/exportDocument"

type ExportPlanMethodName :: Symbol
type ExportPlanMethodName = "l4/exportPlan"

type OntologyMethodName :: Symbol
type OntologyMethodName = "l4/ontology"

------------------------------------------------------
--  CustomMethod typeclass
------------------------------------------------------

class KnownSymbol a => CustomMethod (a :: Symbol) where
  getMethodName :: Proxy a -> T.Text
  getMethodName = T.pack . symbolVal

instance CustomMethod EvalAppMethodName
instance CustomMethod InlineExprsMethodName
instance CustomMethod QueryPlanMethodName
instance CustomMethod AskMethodName
instance CustomMethod RuleLadderMethodName
instance CustomMethod ExportDocumentMethodName
instance CustomMethod ExportPlanMethodName
instance CustomMethod OntologyMethodName

------------------------------------------------------
--  LadderRequestParams typeclass
------------------------------------------------------

class (GHC.Records.HasField "verDocId" params VersionedTextDocumentIdentifier,
       GHC.Records.HasField "rule" params (Maybe T.Text),
       FromJSON params)
      => LadderRequestParams params

instance LadderRequestParams EvalAppRequestParams
instance LadderRequestParams InlineExprsRequestParams
instance LadderRequestParams QueryPlanRequestParams
instance LadderRequestParams RuleLadderRequestParams
