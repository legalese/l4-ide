{-# LANGUAGE DataKinds #-}

{-| Custom LSP protocol types and helpers for the L4 Results Inspector.

The inspector provides structured evaluation results for #EVAL, #EVALTRACE,
#CHECK, #ASSERT directives, enabling rich rendering in the IDE.
-}
module LSP.L4.Inspector where

import Base
import qualified Data.Text as Text

import Data.Aeson (FromJSON(..), ToJSON(..), object, (.:), (.=), withObject)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Aeson
import Data.Aeson.Types (Parser)
import Data.Ratio (numerator, denominator)
import GHC.TypeLits (Symbol)
import Language.LSP.Protocol.Types as LSP
import L4.Parser.SrcSpan (SrcPos(..), SrcRange(..))
import L4.Print (prettyLayout, prettyTypeForDisplay, ConstructorFieldNames)
import L4.Annotation (Anno_(..))
import L4.Syntax (getActual, Decide(..), AppForm(..))

import qualified L4.Export as Export
import qualified L4.Export.Shape as Shape
import qualified L4.FunctionSchema as FSchema
import qualified Data.Map.Strict as Map

import qualified L4.EvaluateLazy as EL
import qualified L4.Evaluate.ValueLazy as Val

------------------------------------------------------
-- l4/evalDirectiveResult method name
------------------------------------------------------

type EvalDirectiveResultMethodName :: Symbol
type EvalDirectiveResultMethodName = "l4/evalDirectiveResult"

------------------------------------------------------
-- Request params
------------------------------------------------------

data EvalDirectiveResultParams = EvalDirectiveResultParams
  { verDocId :: LSP.VersionedTextDocumentIdentifier
  , srcPos :: SrcPos
  , directiveType :: Text
  }
  deriving stock (Eq, Show, Generic)

instance ToJSON EvalDirectiveResultParams where
  toJSON p = object
    [ "verDocId" .= p.verDocId
    , "srcPos" .= srcPosToJson p.srcPos
    , "directiveType" .= p.directiveType
    ]

instance FromJSON EvalDirectiveResultParams where
  parseJSON = withObject "EvalDirectiveResultParams" $ \obj -> do
    verDocId' <- obj .: "verDocId"
    srcPosVal <- obj .: "srcPos"
    srcPos' <- parseSrcPos srcPosVal
    directiveType' <- obj .: "directiveType"
    pure $ EvalDirectiveResultParams verDocId' srcPos' directiveType'

srcPosToJson :: SrcPos -> Aeson.Value
srcPosToJson (MkSrcPos l c) = object ["line" .= l, "column" .= c]

parseSrcPos :: Aeson.Value -> Parser SrcPos
parseSrcPos = withObject "SrcPos" $ \obj ->
  MkSrcPos <$> obj .: "line" <*> obj .: "column"

------------------------------------------------------
-- Response
------------------------------------------------------

-- | Response shape for `l4/evalDirectiveResult`.
--
-- @range@ exposes the directive's full source extent (start + end) so
-- the client can slice the directive body out of the document — a
-- single-line directive has @start.line == end.line@.
data DirectiveResult = DirectiveResult
  { directiveType :: Text
  , prettyText :: Text
  , success :: Maybe Bool
  , structuredValue :: Maybe Aeson.Value
  , range :: SrcRange
  }
  deriving stock (Eq, Show, Generic)

srcRangeToJson :: SrcRange -> Aeson.Value
srcRangeToJson (MkSrcRange s e _ _) = object
  [ "start" .= srcPosToJson s
  , "end" .= srcPosToJson e
  ]

instance ToJSON DirectiveResult where
  toJSON r = object
    [ "directiveType" .= r.directiveType
    , "prettyText" .= r.prettyText
    , "success" .= r.success
    , "structuredValue" .= r.structuredValue
    , "range" .= srcRangeToJson r.range
    ]

instance FromJSON DirectiveResult where
  parseJSON = withObject "DirectiveResult" $ \obj -> do
    directiveType' <- obj .: "directiveType"
    prettyText' <- obj .: "prettyText"
    success' <- obj .: "success"
    structuredValue' <- obj .: "structuredValue"
    rangeVal <- obj .: "range"
    range' <- parseSrcRange rangeVal
    pure $ DirectiveResult directiveType' prettyText' success' structuredValue' range'

parseSrcRange :: Aeson.Value -> Parser SrcRange
parseSrcRange = withObject "SrcRange" $ \obj -> do
  startVal <- obj .: "start"
  endVal <- obj .: "end"
  start' <- parseSrcPos startVal
  end' <- parseSrcPos endVal
  -- length and moduleUri are server-internal; clients only ever
  -- need start/end. Reconstruct placeholder values for the round-trip.
  pure $ MkSrcRange start' end' 0 (toNormalizedUri (LSP.Uri ""))

------------------------------------------------------
-- Converting EvalDirectiveResult to DirectiveResult
------------------------------------------------------

-- | Convert an eval result to a response. The caller must supply the
-- directive's @SrcRange@ — even though @EL.EvalDirectiveResult@ already
-- carries one, the @#CHECK@ path constructs results from
-- @CheckInfo@ where the range lives elsewhere. Forcing it as an
-- argument keeps the two paths uniform.
evalDirectiveToResult
  :: ConstructorFieldNames
  -> Text
  -> SrcRange
  -> EL.EvalDirectiveResult
  -> DirectiveResult
evalDirectiveToResult fields dirType rng evalRes0 =
  DirectiveResult
    { directiveType = dirType
    , prettyText = EL.prettyEvalDirectiveResultWithFields fields evalRes
    , success = case res of
        EL.Assertion EL.Holds              -> Just True
        EL.Assertion EL.Fails              -> Just False
        EL.Assertion (EL.FailsBecause _)   -> Just False
        -- 'Nothing', NOT 'Just False'. This is the one surface where a wrong
        -- answer reaches a caller as a plausible one: a decision service that
        -- was told a refusal is FALSE has been handed an answer the model
        -- declined to give.
        EL.Assertion (EL.Refused _)        -> Nothing
        EL.Assertion (EL.Errored _)        -> Just False
        -- as the Stuck it used to be (UNKNOWN-EVALUATION-SPEC §4.7.4)
        EL.Assertion (EL.Undetermined _)   -> Just False
        EL.Reduction (EL.Reduced _)        -> Just True
        EL.Reduction (EL.ReducedRefused _) -> Nothing
        EL.Reduction (EL.ReducedErrored _) -> Just False
        EL.Reduction (EL.ReducedUndetermined _) -> Just False
    , structuredValue = case res of
        EL.Assertion EL.Holds              -> Just (Aeson.toJSON True)
        EL.Assertion EL.Fails              -> Just (Aeson.toJSON False)
        EL.Assertion (EL.FailsBecause _)   -> Just (Aeson.toJSON False)
        EL.Assertion (EL.Refused _)        -> Nothing
        EL.Assertion (EL.Errored _)        -> Nothing
        EL.Assertion (EL.Undetermined _)   -> Nothing
        EL.Reduction (EL.ReducedErrored _) -> Nothing
        EL.Reduction (EL.ReducedUndetermined _) -> Nothing
        EL.Reduction (EL.ReducedRefused _) -> Nothing
        EL.Reduction (EL.Reduced nf)       -> Just (nfToJson nf)
    , range = rng
    }
  where
    -- The editor shows what a list holds as far as a person reads it (200
    -- elements) and says that it goes on: the text ends in `...`, and the
    -- structured value has `{"$omitted": true}` where the rest of the list is,
    -- not a null that reads as data (legalese/l4-ide#1485).
    evalRes@(EL.MkEvalDirectiveResult _range res _mtrace _led _notes _ _ _) = evalRes0

------------------------------------------------------
-- Simple NF-to-JSON converter
------------------------------------------------------

nfToJson :: Val.NF -> Aeson.Value
nfToJson (Val.MkNF v) = valueToJson v
nfToJson Val.Omitted   = omittedJson

-- | What stands for the part of an answer that was not read, where a list goes
-- on past what the editor shows: an object, so that it cannot be taken for a
-- value, as the string "…" can (legalese/l4-ide#1485).
omittedJson :: Aeson.Value
omittedJson = Aeson.object ["$omitted" .= True]

valueToJson :: Val.Value Val.NF -> Aeson.Value
valueToJson = \case
  Val.ValNumber r ->
    case isInteger r of
      Just i  -> Aeson.toJSON i
      Nothing -> Aeson.toJSON (fromRational r :: Double)
  Val.ValString t -> Aeson.toJSON t
  Val.ValDate day -> Aeson.object ["$type" .= ("Date" :: Text), "value" .= show day]
  Val.ValTime tod -> Aeson.object ["$type" .= ("Time" :: Text), "value" .= show tod]
  Val.ValDateTime utc tz -> Aeson.object ["$type" .= ("DateTime" :: Text), "value" .= show utc, "timezone" .= tz]
  Val.ValNil -> Aeson.toJSON ([] :: [Aeson.Value])
  Val.ValCons hd tl -> Aeson.toJSON (consToList hd tl)
  Val.ValConstructor resolved args ->
    let name = prettyLayout (getActual resolved)
    in case args of
      [] -> case Text.toUpper name of
        "TRUE"  -> Aeson.toJSON True
        "FALSE" -> Aeson.toJSON False
        _       -> Aeson.String name
      _  -> Aeson.object [Aeson.fromText name .= Aeson.toJSON (map nfToJson args)]
  Val.ValUnappliedConstructor resolved -> Aeson.String (prettyLayout (getActual resolved))
  Val.ValAssumed resolved _ -> Aeson.object ["$assumed" .= prettyLayout (getActual resolved)]
  -- a result that holds a term is undetermined, not a value, so this is
  -- only for completeness
  Val.ValTerm t -> Aeson.object ["$unknown" .= prettyLayout t]
  -- Closures and builtins cannot be meaningfully serialized
  Val.ValClosure{} -> Aeson.String "<function>"
  Val.ValNullaryBuiltinFun{} -> Aeson.String "<builtin>"
  Val.ValUnaryBuiltinFun{} -> Aeson.String "<builtin>"
  Val.ValBinaryBuiltinFun{} -> Aeson.String "<builtin>"
  Val.ValConnective{} -> Aeson.String "<function>"
  Val.ValTernaryBuiltinFun{} -> Aeson.String "<builtin>"
  Val.ValPartialTernary{} -> Aeson.String "<partial>"
  Val.ValPartialTernary2{} -> Aeson.String "<partial>"
  Val.ValEnvironment{} -> Aeson.String "<environment>"
  Val.ValObligation{} -> Aeson.String "<obligation>"
  Val.ValROp{} -> Aeson.String "<deferred-op>"
  Val.ValQuantified{} -> Aeson.String "<quantified-obligation>"
  Val.ValBreached{} -> Aeson.object ["$type" .= ("Breach" :: Text)]
  Val.ValHeld answer _ -> valueToJson answer
  Val.ValGroup shown _ -> valueToJson shown

consToList :: Val.NF -> Val.NF -> [Aeson.Value]
consToList hd tl = nfToJson hd : case tl of
  Val.MkNF Val.ValNil       -> []
  Val.MkNF (Val.ValCons h t) -> consToList h t
  -- a cell that was worked out and not shown has nothing after it to show
  -- either, and one mark says that the list goes on
  Val.Omitted | Val.Omitted <- hd -> []
  other                      -> [nfToJson other]

isInteger :: Rational -> Maybe Integer
isInteger r
  | denominator r == 1 = Just (numerator r)
  | otherwise = Nothing

------------------------------------------------------
-- l4/directiveResultsUpdated notification
------------------------------------------------------

type DirectiveResultsUpdatedMethodName :: Symbol
type DirectiveResultsUpdatedMethodName = "l4/directiveResultsUpdated"

-- | A single directive result entry for the notification.
-- @directiveId@ is @"line:col"@ (1-indexed, no URI prefix).
-- @body@ carries the directive's full source body (the inclusive
-- @[start.line .. end.line]@ slice joined by @\\n@). Render sites
-- collapse it to a single line for one-line headers.
data DirectiveUpdateItem = DirectiveUpdateItem
  { directiveId :: Text
  , prettyText  :: Text
  , success     :: Maybe Bool
  , body        :: Text
  } deriving stock (Eq, Show, Generic)

instance ToJSON DirectiveUpdateItem where
  toJSON u = object
    [ "directiveId" .= u.directiveId
    , "prettyText"  .= u.prettyText
    , "success"     .= u.success
    , "body"        .= u.body
    ]

instance FromJSON DirectiveUpdateItem where
  parseJSON = withObject "DirectiveUpdateItem" $ \obj ->
    DirectiveUpdateItem
      <$> obj .: "directiveId"
      <*> obj .: "prettyText"
      <*> obj .: "success"
      <*> obj .: "body"

data DirectiveResultsUpdatedParams = DirectiveResultsUpdatedParams
  { uri     :: Text
  , results :: [DirectiveUpdateItem]
  } deriving stock (Eq, Show, Generic)

instance ToJSON DirectiveResultsUpdatedParams where
  toJSON p = object
    [ "uri"     .= p.uri
    , "results" .= p.results
    ]

instance FromJSON DirectiveResultsUpdatedParams where
  parseJSON = withObject "DirectiveResultsUpdatedParams" $ \obj ->
    DirectiveResultsUpdatedParams
      <$> obj .: "uri"
      <*> obj .: "results"

-- | Convert an 'EL.EvalDirectiveResult' to a 'DirectiveUpdateItem'.
-- Returns 'Nothing' if the result carries no source range.
--
-- @body@ is the directive's full source span — the inclusive
-- @[start.line .. end.line]@ slice joined by @\\n@. Render sites are
-- responsible for truncating to a single line for one-line headers.
evalDirectiveToUpdateItem
  :: ConstructorFieldNames
  -> (Int -> Int -> Text)   -- ^ slice raw source lines, inclusive 1-indexed [startLine, endLine]
  -> EL.EvalDirectiveResult
  -> Maybe DirectiveUpdateItem
evalDirectiveToUpdateItem fields getLines evalRes0
  -- an answer cut short is shown as far as it is read and ends in `...` ('evalDirectiveToResult')
  | evalRes@(EL.MkEvalDirectiveResult (Just (MkSrcRange (MkSrcPos startLine colNo) (MkSrcPos endLine _) _ _)) res _mtrace _led _notes _ _ _) <- evalRes0 =
  Just DirectiveUpdateItem
    { directiveId = Text.pack (show startLine) <> ":" <> Text.pack (show colNo)
    , prettyText  = EL.prettyEvalDirectiveResultWithFields fields evalRes
    , success     = case res of
        EL.Assertion EL.Holds              -> Just True
        EL.Assertion EL.Fails              -> Just False
        EL.Assertion (EL.FailsBecause _)   -> Just False
        -- See 'evalDirectiveToResult': a refusal is not a FALSE verdict.
        EL.Assertion (EL.Refused _)        -> Nothing
        EL.Assertion (EL.Errored _)        -> Just False
        -- as the Stuck it used to be (UNKNOWN-EVALUATION-SPEC §4.7.4)
        EL.Assertion (EL.Undetermined _)   -> Just False
        EL.Reduction (EL.Reduced _)        -> Just True
        EL.Reduction (EL.ReducedRefused _) -> Nothing
        EL.Reduction (EL.ReducedErrored _) -> Just False
        EL.Reduction (EL.ReducedUndetermined _) -> Just False
    , body        = getLines startLine endLine
    }
evalDirectiveToUpdateItem _ _ _ = Nothing

------------------------------------------------------
-- l4/fileChecked notification
------------------------------------------------------

type FileCheckedMethodName :: Symbol
type FileCheckedMethodName = "l4/fileChecked"

-- | Sent after every @didOpen@, @didChange@ and @didSave@ of a document, and
-- for each open document that imports it, once checking and evaluation have
-- finished, whatever they found. @textDocument/publishDiagnostics@ cannot say
-- this: it is debounced, and it is not sent when the diagnostics did not change.
--
-- If a @l4/directiveResultsUpdated@ belongs to the same check, it is sent first.
--
-- @version@ is the version the check covered, read together with the
-- diagnostics. It can be newer than the version of the edit that scheduled this
-- notification, because an edit cancels the check before it, and then every
-- pending notification reports the newer version. So a version that was
-- superseded may never be reported, and a burst of edits may report its last
-- version several times: to wait for an edit, wait for @version >= sent@. It is
-- 'Nothing' only if the store has no version for the file.
--
-- @diagnostics@ is the full list for the file, from every source, in the shape
-- and order of a publish, so a client need not wait for that publish.
data FileCheckedParams = FileCheckedParams
  { uri         :: Text
  , version     :: Maybe Int32
  , diagnostics :: [LSP.Diagnostic]
  } deriving stock (Eq, Show, Generic)

instance ToJSON FileCheckedParams where
  toJSON p = object
    [ "uri"         .= p.uri
    , "version"     .= p.version
    , "diagnostics" .= p.diagnostics
    ]

instance FromJSON FileCheckedParams where
  parseJSON = withObject "FileCheckedParams" $ \obj ->
    FileCheckedParams
      <$> obj .: "uri"
      <*> obj .: "version"
      <*> obj .: "diagnostics"

------------------------------------------------------
-- l4/getExportedFunctions method name
------------------------------------------------------

type GetExportedFunctionsMethodName :: Symbol
type GetExportedFunctionsMethodName = "l4/getExportedFunctions"

------------------------------------------------------
-- Request params
------------------------------------------------------

data GetExportedFunctionsParams = GetExportedFunctionsParams
  { verDocId :: LSP.VersionedTextDocumentIdentifier
  }
  deriving stock (Eq, Show, Generic)

instance ToJSON GetExportedFunctionsParams where
  toJSON p = object
    [ "verDocId" .= p.verDocId
    ]

instance FromJSON GetExportedFunctionsParams where
  parseJSON = withObject "GetExportedFunctionsParams" $ \obj ->
    GetExportedFunctionsParams <$> obj .: "verDocId"

------------------------------------------------------
-- Response types
------------------------------------------------------

data ExportedFunctionSummary = ExportedFunctionSummary
  { name :: !Text
  , description :: !Text
  , isDefault :: !Bool
  , returnType :: !Text
  , parameters :: !FSchema.Parameters
  , returnSchema :: !(Maybe FSchema.Parameter)
  -- ^ Structured JSON Schema of the return type (same shape jl4-service
  -- serves from its per-function endpoint), so the deploy sidebar can
  -- recursively diff the return value for backwards compatibility.
  , srcLine :: !(Maybe Int)
  , unpublishedDefaults :: ![Text]
  -- ^ Inputs whose declared @TYPICALLY@ the schema does not publish: today an
  -- @ASSUME@'s ('Export.honouredDefault' drops it). Such an input has no
  -- @default@ key in 'parameters', which reads the same as an input with no
  -- default at all, so the deploy sidebar needs the names to say that the file
  -- gives it one that callers do not see. Empty for nearly every function, and
  -- then left out of the JSON.
  }
  deriving stock (Eq, Show, Generic)

instance ToJSON ExportedFunctionSummary where
  toJSON f = object $
    [ "name" .= f.name
    , "description" .= f.description
    , "isDefault" .= f.isDefault
    , "returnType" .= f.returnType
    , "parameters" .= f.parameters
    ]
    ++ maybe [] (\rs -> ["returnSchema" .= rs]) f.returnSchema
    ++ case f.srcLine of
      Nothing -> []
      Just l -> ["srcLine" .= l]
    ++ [ "unpublishedDefaults" .= f.unpublishedDefaults | not (null f.unpublishedDefaults) ]

-- | An error that stops the file from being deployed, in the file itself or in
-- a module it imports (see "LSP.L4.BlockingErrors").
data BlockingError = BlockingError
  { uri :: !Text
  , line :: !Int
  -- ^ 1-based
  , message :: !Text
  }
  deriving stock (Eq, Show, Generic)

instance ToJSON BlockingError where
  toJSON e = object
    [ "uri" .= e.uri
    , "line" .= e.line
    , "message" .= e.message
    ]

data GetExportedFunctionsResponse = GetExportedFunctionsResponse
  { functions :: [ExportedFunctionSummary]
  , importedFiles :: [Text]
  , blockingErrors :: [BlockingError]
  -- ^ Non-empty when the file must not be deployed.
  }
  deriving stock (Eq, Show, Generic)

instance ToJSON GetExportedFunctionsResponse where
  toJSON r = object
    [ "functions" .= r.functions
    , "importedFiles" .= r.importedFiles
    , "blockingErrors" .= r.blockingErrors
    ]

------------------------------------------------------
-- Converting ExportedFunction to ExportedFunctionSummary
------------------------------------------------------

-- | Convert an 'Export.ExportedFunction' to an 'ExportedFunctionSummary'
-- using the shared FunctionSchema logic from jl4-core.
exportedFunctionToSummary
  :: Shape.ShapeEnv
  -> Export.ExportedFunction
  -> ExportedFunctionSummary
exportedFunctionToSummary env ef =
  let
    mkParam :: Export.ExportedParam -> (Text, FSchema.Parameter)
    mkParam ep =
      let base = case ep.paramType of
            Nothing -> FSchema.Parameter
              { parameterType = "object"
              , parameterAlias = Nothing
              , parameterFormat = Nothing
              , parameterEnum = []
              , parameterDescription = ""
              , parameterProperties = Nothing
              , parameterPropertyOrder = Nothing
              , parameterItems = Nothing
              , parameterRequired = Nothing
              , parameterL4Type = Nothing
              , parameterDefault = Nothing
              , parameterOneOf = Nothing
              }
            -- The caller leaves out what the export check refuses, so every
            -- input here has a shape.
            Just ty -> either (const FSchema.uncheckedParameter) id (FSchema.typeToParameter env ty)
          desc = case ep.paramDescription of
            Just d  -> d
            Nothing -> base.parameterDescription
      in ( ep.paramName
         , base
             { FSchema.parameterDescription = desc
             , FSchema.parameterDefault = FSchema.typicallyToJson =<< Export.honouredDefault ep
             }
         )

    paramPairs = map mkParam ef.exportParams
    params = FSchema.MkParameters
      { parameterMap = Map.fromList paramPairs
      -- Only non-optional params are required. Mirrors jl4-service's
      -- Compiler.parametersFromExport; marking every param required here
      -- made the deploy sidebar's breaking-change diff report optional
      -- params (e.g. MAYBE-typed object inputs) as "now required" on
      -- every redeploy, since the deployed schema correctly omits them.
      -- A defaulted input is optional there too (W2), and carries its default.
      , required = [ep.paramName | ep <- ef.exportParams, Export.isRequiredInput ep]
      }

    -- Use prettyTypeForDisplay (not plain prettyLayout) so residual inference
    -- variables normalise to stable names; this must match jl4-service's
    -- returnTypeDisplay since the deploy sidebar diffs the two strings.
    retType = case ef.exportReturnType of
      Nothing -> "unknown"
      Just ty -> prettyTypeForDisplay ty

    -- Structured return schema, mirroring jl4-service's Compiler.
    mReturnSchema = case ef.exportReturnType of
      Just retTy -> either (const Nothing) Just (FSchema.typeToParameter env retTy)
      Nothing -> Nothing

    -- Extract line number from the function name's AppForm annotation
    MkDecide _ _ (MkAppForm (Anno _ appRange _) _ _ _) _ = ef.exportDecide
    fnLine = fmap (\r -> r.start.line) appRange

    -- A default the file declares but 'mkParam' leaves out of the schema.
    unpublished =
      [ ep.paramName
      | ep <- ef.exportParams
      , isJust ep.paramDefault
      , isNothing (FSchema.typicallyToJson =<< Export.honouredDefault ep)
      ]
  in
    ExportedFunctionSummary
      { name = ef.exportName
      , description = ef.exportDescription
      , isDefault = ef.exportIsDefault
      , returnType = retType
      , parameters = params
      , returnSchema = mReturnSchema
      , srcLine = fnLine
      , unpublishedDefaults = unpublished
      }
