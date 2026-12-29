{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

module Backend.Api (
  module Backend.Api,
  TraceLevel (..),
  StateGraphFormat (..),
  StateGraphInfo (..),
  StateGraphListResponse (..),
) where

import Control.Applicative ((<|>))
import Control.DeepSeq (NFData)
import Control.Monad.Trans.Except (ExceptT)
import Data.Aeson as Aeson
import qualified Data.Aeson.Key as Aeson
import qualified Data.Aeson.KeyMap as Aeson
import Data.Aeson.Types as Aeson
import Data.Bifunctor (bimap)
import qualified Data.Foldable as Foldable
import Data.Map.Strict (Map)
import qualified Data.Scientific as Scientific
import Data.Set (Set)
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.Read as TextReader
import qualified Data.Vector as V
import GHC.Generics (Generic)
import Optics.Cons
import Servant.API
import Data.OpenApi (ToSchema)
import L4.EvaluateLazy.Machine (jsonForMessage)
import L4.Utils.Ratio (fromScientific, numberExpected, numerator)

type FunctionName = Text

data FnLiteral
  = FnLitInt !Integer
  | FnLitDouble !Double
  | FnLitBool !Bool
  | FnLitString !Text
  | FnArray [FnLiteral]
  | FnObject [(Text, FnLiteral)]
  | FnUncertain
  | FnUnknown
  deriving (Show, Read, Ord, Eq, Generic)
  deriving anyclass (NFData)

instance ToJSON FnLiteral where
  toJSON = \ case
    -- Use proper JSON types for symmetric ToJSON/FromJSON roundtripping
    FnLitInt val -> Number $ fromIntegral val
    FnLitDouble val -> Number $ Scientific.fromFloatDigits val
    FnLitBool val -> Bool val
    FnLitString val -> String val
    FnArray vals -> Array $ V.fromList $ fmap toJSON vals
    FnObject ps -> Object $ Aeson.fromList $ fmap (bimap Aeson.fromText toJSON) ps
    FnUncertain -> Object $ Aeson.fromList []
    FnUnknown -> Null

instance FromJSON FnLiteral where
  parseJSON = \ case
    -- JSON Strings should remain strings, not be coerced to numbers
    -- (Type coercion is only for query parameters via FromHttpApiData)
    String val -> pure $ FnLitString val
    Bool val -> pure $ FnLitBool val
    Number val
      -- Check if it's an integer (no fractional part) - supports arbitrary precision
      | Scientific.isInteger val -> case fromScientific val of
          Just r -> pure $ FnLitInt $ numerator r
          Nothing -> fail $ Text.unpack $ numberExpected <> ", but got: " <> jsonForMessage (Number val)
      -- Otherwise it's a floating point number
      | Right d <- Scientific.toBoundedRealFloat val -> pure $ FnLitDouble d
      | otherwise -> Aeson.typeMismatch "Failed to parse number into bounded real" (Number val)
    Null -> pure FnUnknown
    Array vals -> FnArray <$> traverse parseJSON (Foldable.toList vals)
    Object o
      | [] <- Aeson.toList o -> pure FnUncertain
      | otherwise -> do
          ps <- traverse (\(k, v) -> fmap (Aeson.toText k,) (parseJSON v)) (Aeson.toList o)
          pure $ FnObject ps

-- | Control how much trace information to return
data TraceLevel
  = TraceNone  -- ^ No trace, result only
  | TraceFull  -- ^ Full evaluation trace
  deriving (Show, Eq, Ord, Enum, Bounded, Generic)

instance FromHttpApiData TraceLevel where
  parseQueryParam t = case Text.toLower t of
    "none" -> Right TraceNone
    "full" -> Right TraceFull
    _ -> Left $ "Invalid trace level: " <> t <> ". Expected: none, full"

instance ToHttpApiData TraceLevel where
  toQueryParam TraceNone = "none"
  toQueryParam TraceFull = "full"

data EvalBackend
  = JL4
  deriving ()
  deriving stock (Show, Eq, Ord, Enum, Read, Bounded, Generic)

instance FromHttpApiData EvalBackend where
  parseQueryParam = \case
    "jl4" -> Right JL4
    "JL4" -> Right JL4
    other -> Left $ "Invalid eval backend: " <> other <> ". Expected: JL4"

instance ToJSON EvalBackend where
  toJSON = Aeson.String . \case
    JL4 -> "jl4"

instance FromJSON EvalBackend where
  parseJSON (Aeson.String s) =
    case Text.toLower s of
      "jl4" -> pure JL4
      o -> Aeson.prependFailure "EvalBackend" (Aeson.typeMismatch "String" $ Aeson.String o)
  parseJSON o = Aeson.prependFailure "EvalBackend" (Aeson.typeMismatch "String" o)

instance ToJSONKey EvalBackend

instance FromJSONKey EvalBackend

-- | T4's presumption switch (specs/todo/TYPICALLY-ONE-BEHAVIOUR-SPEC.md §5),
-- under the names of Meng's original Default design (T3c): an argument a
-- request leaves out takes its @TYPICALLY@ default under @"soft"@ (the
-- default), and under @"hard"@ is treated as absent with no default. @null@
-- never takes a default either way (T3).
data Presumption
  = PresumeSoft
  | PresumeHard
  deriving stock (Show, Read, Ord, Eq, Enum, Bounded, Generic)

instance ToJSON Presumption where
  toJSON = Aeson.String . \case
    PresumeSoft -> "soft"
    PresumeHard -> "hard"

instance FromJSON Presumption where
  parseJSON = Aeson.withText "Presumption" $ \t -> case Text.toLower t of
    "soft" -> pure PresumeSoft
    "hard" -> pure PresumeHard
    other  -> fail ("presumption must be \"soft\" or \"hard\", not " <> show other)

data FnArguments = FnArguments
  { fnEvalBackend :: Maybe EvalBackend
  , fnArguments :: Map Text (Maybe FnLiteral)
  , presumption :: Maybe Presumption
    -- ^ absent means @"soft"@
  }
  deriving stock (Show, Read, Ord, Eq, Generic)

instance ToJSON FnArguments where
  toJSON fa = Aeson.object $
    [ "arguments" .= fa.fnArguments ]
    <> maybe [] (\b -> ["evalBackend" .= b]) fa.fnEvalBackend
    <> maybe [] (\p -> ["presumption" .= p]) fa.presumption

instance FromJSON FnArguments where
  parseJSON = Aeson.withObject "FnArguments" $ \o ->
    FnArguments
      <$> (o .:? "evalBackend"  <|> o .:? "fnEvalBackend")
      <*> o .: "arguments"
      <*> o .:? "presumption"

newtype RunFunction = RunFunction
  { -- | Run a function with parameters
    runFunction ::
      [(Text, Maybe FnLiteral)] ->
      -- ^ Parameters to the function
      Maybe (Set Text) ->
      -- ^ Output filter, as the function may return a record of
      -- outputs.
      -- If this filter is 'Nothing', we do not filter anything.
      TraceLevel ->
      -- ^ Control whether to return full trace or just result
      Bool ->
      -- ^ Include GraphViz DOT output (only meaningful when trace level is full)
      Presumption ->
      -- ^ Whether an argument left out takes its TYPICALLY default
      ExceptT EvaluatorError IO ResponseWithReason
  }

-- | A Function declaration is the definition of a function from the
-- perspective of this decision REST API.
data FunctionDeclaration = FunctionDeclaration
  { name :: !Text
  -- ^ Name of the function.
  -- Used in the interpreter of the various backends.
  , description :: !Text
  -- ^ A description of the function.
  , longNames :: !(Set Text)
  -- ^ A set of parameter names which the function can be called with.
  , nameMapping :: !(Map Text Text)
  -- ^ How to translate 'short' names to their 'long' counter part.
  }

-- | GraphViz DOT source for trace visualization.
-- Only raw DOT text is returned; clients render it themselves.
newtype GraphVizResponse = GraphVizResponse
  { dot :: Text
    -- ^ Raw DOT text for callers who want to render or post-process traces themselves.
  }
  deriving (Show, Read, Ord, Eq, Generic)
  deriving anyclass (FromJSON, ToJSON, ToSchema, NFData)

-- | Evaluation result with symmetric JSON serialization.
-- The output uses 'result' (a JSON object) to mirror the input 'arguments'.
data ResponseWithReason = ResponseWithReason
  { fnResult :: Map Text FnLiteral
  -- ^ Result values as a JSON object, mirrors arguments input convention.
  , reasoning :: Reasoning
  , graphviz :: Maybe GraphVizResponse
  , presumed :: [Text]
  -- ^ The defaults the answer rests on (T6 of
  -- specs/todo/TYPICALLY-ONE-BEHAVIOUR-SPEC.md). Most entries are arguments
  -- the request left out whose TYPICALLY default the evaluation read: an
  -- argument's name, or the path to a record field inside one
  -- (@config.timeout@). A default the rules themselves took is listed too,
  -- written @WITH rule: input@, and one from a decode the rules made as
  -- @JSONDECODE T: path@, in either presumption mode, so an entry with such a
  -- prefix is not an input of the request. Always present, and empty when the
  -- answer rests on no default.
  , warnings :: [Text]
  -- ^ What the answer was given despite, one entry for each name of the
  -- request's @arguments@ that matches no input of the rule, as
  -- 'L4.Presumption.unknownNamesText' words it (@Unknown parameter 'factro'
  -- (did you mean 'factor'?). A name that matches no input is ignored, ...@):
  -- the answer does not use it. Only an answer has it, and only when there is
  -- something to say: it is left out of the JSON when empty, so that every
  -- response without one is byte-for-byte what it was (legalese\/l4-ide#1390;
  -- the name, and 'warnings' beside @presumed@ and not in a case's
  -- @diagnostics@, are assumed, not ruled, 2026-12-26: decided by Claude,
  -- pending Meng's review). A refusal does not carry it (decided by Claude
  -- 2026-12-26, pending Meng's review: 'EvaluatorRefused' has no slot for it,
  -- and @presumed@ still lists the input a misspelt name left out). The batch
  -- endpoint reports it for each answered case as @\@warnings@, beside
  -- @\@presumed@.
  }
  deriving (Show, Read, Ord, Eq, Generic)
  deriving anyclass (NFData)

-- | The same response with its warnings changed. A function of its own, because
-- a record update of @warnings@ is ambiguous where "Types" is imported too:
-- 'Types.OutputCase' has a field of that name.
mapWarnings :: ([Text] -> [Text]) -> ResponseWithReason -> ResponseWithReason
mapWarnings f rwr = rwr { warnings = f rwr.warnings }

-- | Derive the response tag based on content present.
responseTag :: ResponseWithReason -> Text
responseTag rwr
  | Just _ <- rwr.graphviz = "GraphVizResponse"
  | not (isEmptyReasoning rwr.reasoning) = "TraceResponse"
  | otherwise = "SimpleResponse"

instance ToJSON ResponseWithReason where
  toJSON rwr = Aeson.object $
    [ "result" .= rwr.fnResult
    , "presumed" .= rwr.presumed
    ]
    <> (if isEmptyReasoning rwr.reasoning then [] else ["reasoning" .= rwr.reasoning])
    <> maybe [] (\g -> ["graphviz" .= g]) rwr.graphviz
    <> (if null rwr.warnings then [] else ["warnings" .= rwr.warnings])

instance FromJSON ResponseWithReason where
  parseJSON = Aeson.withObject "ResponseWithReason" $ \o ->
    ResponseWithReason
      <$> (o .: "result" <|> o .: "fnResult")
      <*> (o .:? "reasoning" .!= emptyReasoning)
      <*> o .:? "graphviz"
      <*> (o .:? "presumed" .!= [])
      <*> (o .:? "warnings" .!= [])

-- | A reasoning tree node with optional children.
-- Flattened for clean JSON: { exampleCode, explanation, children }
data Reasoning = Reasoning
  { exampleCode :: [Text]
  , explanation :: [Text]
  , children    :: [Reasoning]
  }
  deriving (Show, Read, Ord, Eq, Generic)
  deriving anyclass (FromJSON, ToJSON, NFData)

emptyReasoning :: Reasoning
emptyReasoning = Reasoning
  { exampleCode = []
  , explanation = []
  , children    = []
  }

isEmptyReasoning :: Reasoning -> Bool
isEmptyReasoning r =
  null r.exampleCode && null r.explanation && null r.children

emptyTree :: Reasoning
emptyTree = emptyReasoning

-- | Why an evaluation came back with no answer. Most constructors are some
-- form of panic: the execution of a function had to be interrupted for
-- /some/ reason, and the message may hint at what went wrong.
-- 'EvaluatorRefused' is not a panic: the model declined to answer, with the
-- reason its author wrote.
data EvaluatorError
  = InterpreterError !Text
  | EvaluatorRefused !Text ![Text]
    -- ^ The L4 program REFUSED: it declined to answer, with the reason the
    -- author wrote. Deliberately NOT an 'InterpreterError' — that reads as a
    -- server fault, and a refusal is a designed answer of the model.
    --
    -- The list is the refusal's @presumed@ (T6: "every service response"):
    -- a refusal that rests on a default says which, so the caller can see it.
    -- For an entry that names an input of the request, supplying that input
    -- might turn the refusal into an answer. A @WITH rule: input@ entry is a
    -- default the rules took at their own call, which no request can supply.
  | EvaluatorLimited !LimitHit !Text
    -- ^ The evaluation was stopped by one of the service's limits before it
    -- finished, with the message the batch endpoint reports. Not an
    -- 'InterpreterError' either: nothing in the model or the input is known
    -- to be wrong, and a higher limit or a less busy service might let the
    -- same case finish. Only the batch endpoint produces it; a single
    -- evaluation that hits a limit is still a 500.
  | RequiredParameterMissing !ParameterMismatch
  | UnknownArguments ![Text]
  | CannotHandleParameterType !FnLiteral
  | CannotHandleUnknownVars
  deriving stock (Show, Read, Ord, Eq, Generic)
  deriving anyclass (NFData)

-- | Which of an evaluation's two limits stopped it: @--eval-timeout@ or
-- @--max-eval-memory-mb@. On the wire, @"time"@ or @"memory"@.
data LimitHit = TimeLimitHit | AllocationLimitHit
  deriving stock (Show, Read, Ord, Eq, Enum, Bounded, Generic)
  deriving anyclass (NFData)

instance ToJSON LimitHit where
  toJSON = \case
    TimeLimitHit -> String "time"
    AllocationLimitHit -> String "memory"

instance FromJSON LimitHit where
  parseJSON = withText "LimitHit" \case
    "time" -> pure TimeLimitHit
    "memory" -> pure AllocationLimitHit
    other -> fail ("Unknown limit: " <> Text.unpack other)

-- | The derived encoding, except that a refusal keeps its reason as a string
-- under @contents@, as it was before it carried @presumed@, and puts
-- @presumed@ beside it: @{"tag": "EvaluatorRefused", "contents": reason,
-- "presumed": [...]}@.
instance ToJSON EvaluatorError where
  toJSON = \case
    EvaluatorRefused reason presumedInputs -> Aeson.object
      [ "tag" .= ("EvaluatorRefused" :: Text)
      , "contents" .= reason
      , "presumed" .= presumedInputs
      ]
    EvaluatorLimited hit msg -> Aeson.object
      [ "tag" .= ("EvaluatorLimited" :: Text)
      , "contents" .= msg
      , "limit" .= hit
      ]
    other -> Aeson.genericToJSON Aeson.defaultOptions other

instance FromJSON EvaluatorError where
  parseJSON v = case v of
    Object o | Just (String "EvaluatorRefused") <- Aeson.lookup "tag" o ->
      EvaluatorRefused <$> o .: "contents" <*> (o .:? "presumed" .!= [])
    Object o | Just (String "EvaluatorLimited") <- Aeson.lookup "tag" o ->
      EvaluatorLimited <$> o .: "limit" <*> o .: "contents"
    _ -> Aeson.genericParseJSON Aeson.defaultOptions v

prettyEvaluatorError :: EvaluatorError -> Text
prettyEvaluatorError = \case
  InterpreterError msg -> msg
  EvaluatorRefused reason presumedInputs ->
    "The model refuses to answer: " <> reason
      <> (if null presumedInputs then ""
          else " (resting on the defaults of " <> Text.intercalate ", " presumedInputs <> ")")
  EvaluatorLimited _ msg -> msg
  RequiredParameterMissing pm ->
    "Required parameter missing: expected " <> Text.pack (show pm.expected)
    <> " parameter(s), but got " <> Text.pack (show pm.actual)
  UnknownArguments args ->
    "Unknown argument(s): " <> Text.intercalate ", " args
  CannotHandleParameterType lit ->
    "Cannot handle parameter type: " <> jsonForMessage (toJSON lit)
  CannotHandleUnknownVars ->
    "Cannot handle unknown variables in input"

data ParameterMismatch = ParameterMismatch
  { expected :: !Int
  , actual :: !Int
  }
  deriving stock (Show, Read, Ord, Eq, Generic)
  deriving anyclass (FromJSON, ToJSON, NFData)

instance FromHttpApiData FnLiteral where
  parseQueryParam t = Right $ parseTextAsFnLiteral t

parseTextAsFnLiteral :: Text -> FnLiteral
parseTextAsFnLiteral t
  | Right (d, "") <- TextReader.signed TextReader.decimal t = FnLitInt d
  | Right (d, "") <- TextReader.double t = FnLitDouble d
  | Just b <- parseAsBool = FnLitBool b
  | Just st <- stripQuotes = FnLitString st
  | otherwise = FnLitString t
 where
  parseAsBool = case Text.toLower t of
    "true" -> Just True
    "false" -> Just False
    "yes" -> Just True
    "no" -> Just False
    _ -> Nothing

  stripQuotes = do
    ('\"', t') <- uncons t
    (t'', '\"') <- unsnoc t'
    pure t''

-- ----------------------------------------------------------------------------
-- State Graph Types
-- ----------------------------------------------------------------------------

-- | Format for state graph output
data StateGraphFormat
  = StateGraphDot  -- ^ GraphViz DOT text
  | StateGraphSvg  -- ^ SVG image
  | StateGraphPng  -- ^ PNG image
  deriving (Show, Eq, Ord, Enum, Bounded, Generic)

instance FromHttpApiData StateGraphFormat where
  parseQueryParam t = case Text.toLower t of
    "dot" -> Right StateGraphDot
    "svg" -> Right StateGraphSvg
    "png" -> Right StateGraphPng
    _ -> Left $ "Invalid state graph format: " <> t <> ". Expected: dot, svg, png"

instance ToHttpApiData StateGraphFormat where
  toQueryParam StateGraphDot = "dot"
  toQueryParam StateGraphSvg = "svg"
  toQueryParam StateGraphPng = "png"

-- | Basic information about a state graph
data StateGraphInfo = StateGraphInfo
  { graphName :: Text
  , graphDescription :: Maybe Text
  }
  deriving (Show, Read, Ord, Eq, Generic)
  deriving anyclass (FromJSON, ToJSON, ToSchema)

-- | Response for listing all state graphs in a module
newtype StateGraphListResponse = StateGraphListResponse
  { graphs :: [StateGraphInfo]
  }
  deriving (Show, Read, Ord, Eq, Generic)
  deriving anyclass (FromJSON, ToJSON, ToSchema)
