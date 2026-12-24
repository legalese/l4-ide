-- | Shared utilities used across multiple service modules.
--
-- Consolidates duplicated logic from Application, McpServer, ControlPlane,
-- and DataPlane into a single location.
module Shared (
  -- * Scope filtering
  matchesScope,
  -- * Metadata collection
  collectMetadataEntries,
  collectDeploymentMetadata,
  collectRefusedExports,
  visibleRefused,
  findRefused,
  refusedExportReason,
  -- * Exceptions
  trySynchronous,
  -- * JSON error encoding
  jsonError,
  -- * Property name sanitization and remapping
  asciiName,
  sanitizeFunctionName,
  functionUrlNames,
  resolveFunctionName,
  hasLetterOutsideAscii,
  nameCode,
  sanitizePropertyNameRaw,
  sanitizePropertyName,
  sanitizePropertyNames,
  sanitizeParameters,
  -- * The reserved presumption argument (MCP and WebMCP)
  presumptionKey,
  presumptionSchema,
  presumptionCollision,
  inputSanitizedTo,
  buildPropertyReverseMap,
  remapFnLiteralKeys,
  remapArguments,
  -- * Render-meta annotation
  annotateSanitizedNames,
  AnnotatedFunctionSummary (..),
  encodeMetadataCache,
  -- * Error text sanitization
  sanitizeFieldNamesInText,
  -- * Collision detection
  validateNoSanitizationCollisions,
) where

import Backend.Api (FnLiteral (..))
import qualified BundleStore
import Types

import Control.Concurrent.STM (readTVarIO)
import Control.Exception (SomeAsyncException (..), SomeException, fromException, throwIO, try)
import Control.Monad.IO.Class (liftIO)
import Control.Monad.Trans.Reader (ask)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Aeson.Key
import qualified Data.Aeson.KeyMap as Aeson.KeyMap
import Data.Aeson ((.=), object)
import qualified Data.ByteString.Lazy as LBS
import Data.Char (isAlphaNum, isAscii, isMark)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Maybe as Maybe
import Data.Map.Strict (Map)
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as Text
import Data.Text.Normalize (NormalizationMode (NFKD), normalize)
import L4.FunctionSchema (Parameters (..), Parameter (..))
import Numeric (showHex)

-- | Check if a deployment/function matches the scope filter.
--
-- The scope is a comma-separated list of patterns, each of the form
-- @deploymentId/functionName@. Either part may be @*@ to match all.
-- If scope is 'Nothing', everything matches.
matchesScope :: Maybe Text -> Text -> Text -> Bool
matchesScope Nothing _ _ = True
matchesScope (Just scope) deployId fnName =
  any matchPattern (Text.splitOn "," scope)
 where
  matchPattern pat =
    let trimmed = Text.strip pat
        (depPat, rest) = Text.breakOn "/" trimmed
        fnPat = if Text.null rest then "*" else Text.drop 1 rest
    in (depPat == "*" || depPat == deployId)
       && (fnPat == "*" || fnPat == fnName)

-- | Collect metadata entries from all deployments, optionally filtered by scope.
-- Returns a list of (deploymentId, FunctionSummary) pairs.
--
-- For ready deployments, metadata comes from the in-memory registry.
-- For pending/compiling/failed deployments, it falls back to the disk cache.
collectMetadataEntries :: Maybe Text -> AppM [(Text, FunctionSummary)]
collectMetadataEntries mScope = do
  env <- ask
  registry <- liftIO . readTVarIO $ env.deploymentRegistry
  let store = env.bundleStore

  liftIO $ fmap concat $ mapM (\(did, state) -> do
    mMeta <- case state of
      DeploymentReady _ meta -> pure (Just meta)
      _ -> do
        mBytes <- BundleStore.loadMetadataCache store did.unDeploymentId
        case mBytes of
          Just bytes -> case Aeson.eitherDecode bytes of
            Right meta -> pure (Just meta)
            Left _ -> pure Nothing
          Nothing -> pure Nothing
    pure $ case mMeta of
      Nothing -> []
      Just meta ->
        [ (did.unDeploymentId, fn)
        | fn <- meta.metaFunctions
        , matchesScope mScope did.unDeploymentId fn.fsName
        ]
    ) (Map.toList registry)

-- | Collect full deployment metadata, optionally filtered by scope.
-- Returns (deploymentId, DeploymentMetadata) pairs with functions filtered by scope.
collectDeploymentMetadata :: Maybe Text -> AppM [(Text, DeploymentMetadata)]
collectDeploymentMetadata mScope = do
  env <- ask
  registry <- liftIO . readTVarIO $ env.deploymentRegistry
  let store = env.bundleStore

  liftIO $ fmap concat $ mapM (\(did, state) -> do
    mMeta <- case state of
      DeploymentReady _ meta -> pure (Just meta)
      _ -> do
        mBytes <- BundleStore.loadMetadataCache store did.unDeploymentId
        case mBytes of
          Just bytes -> case Aeson.eitherDecode bytes of
            Right meta -> pure (Just meta)
            Left _ -> pure Nothing
          Nothing -> pure Nothing
    pure $ case mMeta of
      Nothing -> []
      Just meta ->
        let filteredFns = [ fn | fn <- meta.metaFunctions
                               , matchesScope mScope did.unDeploymentId fn.fsName ]
            -- Include deployment if it has matching functions OR if scope matches deployment wildcard
            depMatches = matchesScope mScope did.unDeploymentId "*"
        in if null filteredFns && not depMatches
           then []
           else [(did.unDeploymentId, meta { metaFunctions = filteredFns })]
    ) (Map.toList registry)

-- | The exports that deployments in scope left out because the export check
-- refuses them ('metaRefusedExports'), with the deployment's ID, as far as
-- the caller may see them ('visibleRefused').
collectRefusedExports :: Visibility -> Maybe Text -> AppM [(Text, RefusedExport)]
collectRefusedExports vis mScope = do
  metas <- collectDeploymentMetadata mScope
  pure
    [ (did, r)
    | (did, meta) <- metas
    , r <- visibleRefused vis meta.metaRefusedExports
    , matchesScope mScope did r.reName
    ]

-- | The refused exports a caller may see. They name rules and quote their
-- inputs, so a caller that may not see functions (@X-Include-Functions:
-- false@) sees none, and one that may not see files (@X-Include-Files:
-- false@) sees no file. Every surface that names them (the deployment status,
-- the job status, MCP's @tools/list@ and the reason a call is given) goes
-- through here.
visibleRefused :: Visibility -> [RefusedExport] -> [RefusedExport]
visibleRefused vis rs
  | not vis.showFunctions = []
  | vis.showFiles = rs
  | otherwise = [r { reFile = "" } | r <- rs]

-- | Why a call to an export the deployment left out gets no answer: the same
-- words on REST (a 404) and MCP (an error for the tool call). Each reason
-- names the rule and says it cannot be deployed ('Export.prettyExportError').
refusedExportReason :: RefusedExport -> Text
refusedExportReason r = Text.intercalate "; " r.reReasons

-- | The refused export, among those the caller may see, that a call by this
-- name would have reached: by its exact name, else by the same sanitized
-- name, as 'DataPlane.requireFunction' matches a served one. Only consulted
-- once no served function answers to the name, so an entry whose name is also
-- served ('reNameServed') is never the answer to a call that was served.
findRefused :: Visibility -> DeploymentMetadata -> Text -> Maybe RefusedExport
findRefused vis meta fnName =
  case [r | r <- rs, r.reName == fnName] of
    (r : _) -> Just r
    [] -> case [r | r <- rs, sanitizeFunctionName r.reName == sanitizeFunctionName fnName] of
      (r : _) -> Just r
      [] -> Nothing
 where
  rs = visibleRefused vis meta.metaRefusedExports

-- | 'try' for what a computation raises by itself. An asynchronous exception
-- (the limits' timeout and allocation counter, a cancelled request) is not the
-- computation's own and passes through; anything else is returned.
trySynchronous :: IO a -> IO (Either SomeException a)
trySynchronous act = try act >>= \case
  Left e | Just (SomeAsyncException _) <- fromException e -> throwIO e
  r -> pure r

-- | Encode an error message as a JSON object: @{\"error\": \"...\"}@
jsonError :: Text -> LBS.ByteString
jsonError msg = Aeson.encode $ object ["error" .= msg]

-- | Encode 'DeploymentMetadata' for the on-disk metadata cache, annotating
-- each function's @parameters@ and @returnSchema@ with @x-sanitized-name@ at
-- compile time (via 'AnnotatedFunctionSummary'). jl4-service ignores the
-- annotation when it reloads the cache (Parameter's FromJSON drops unknown
-- fields and the names are recomputed at response time), but a reader of the
-- raw cache JSON can serve the annotated function-schema
-- endpoint — and derive the MCP sanitised-key schema — without
-- re-implementing the sanitisation algorithm.
encodeMetadataCache :: DeploymentMetadata -> LBS.ByteString
encodeMetadataCache meta =
  Aeson.encode $ case Aeson.toJSON meta of
    Aeson.Object o
      | not (null meta.metaFunctions) ->
          Aeson.Object $ Aeson.KeyMap.insert "functions"
            (Aeson.toJSON (map AnnotatedFunctionSummary meta.metaFunctions)) o
    v -> v

-- ----------------------------------------------------------------------------
-- Property name sanitization and remapping
-- ----------------------------------------------------------------------------

-- | An L4 name as a tool or property name, at most @maxLen@ long. The
-- result matches Anthropic's regex `^[a-zA-Z0-9_-]{1,64}$` (no dots allowed,
-- even though MCP spec is more permissive).
--
-- * Punctuation and spaces become hyphens.
-- * Accented letters become plain ones: @Gebühr@ is @Gebuhr@.
-- * A name with letters that have no plain form (Hebrew, Chinese) keeps what
--   it can and ends in a code made from the whole name, so that two such
--   names stay two. @word@ stands in when nothing is left to keep. The
--   result is then never longer than @maxLen@: where @maxLen@ leaves no room
--   for a whole @word@ and the code (it is 11 and 12 for @rule@ and @input@),
--   the start of @word@ is what is left, and the code alone below 8.
-- * A name with no letter or digit at all is @_unnamed@, 8 characters whatever
--   @maxLen@ is. No caller passes less than 20.
--
-- Sanitizing a sanitized name changes nothing.
asciiName :: Text -> Int -> Text -> Text
asciiName word maxLen name
  | Text.any isLost name =
      let room = maxLen - 7
          kept = Text.dropWhileEnd (== '-') (Text.take room plain)
          stem = if Text.null kept then Text.take room word else kept
          code = nameCode 6 (sanitizePropertyNameRaw name)
      in if Text.null stem then Text.take maxLen code else stem <> "-" <> code
  | Text.null plain = "_unnamed"
  | otherwise = Text.take maxLen plain
 where
  plain = hyphenate (`elem` ("_-" :: String)) (Text.concatMap plainLetter name)
  isLost c = isAlphaNum c && not (Text.all isAscii (plainLetter c))

-- | A letter without its accents, in ASCII where it has such a form.
plainLetter :: Char -> Text
plainLetter c
  | isAscii c || not (isAlphaNum c) = Text.singleton c
  | otherwise = case c of
      -- letters that Unicode does not split into a plain one and an accent
      'ß' -> "ss"; 'ẞ' -> "SS"
      'æ' -> "ae"; 'Æ' -> "AE"
      'œ' -> "oe"; 'Œ' -> "OE"
      'ø' -> "o" ; 'Ø' -> "O"
      'ł' -> "l" ; 'Ł' -> "L"
      'đ' -> "d" ; 'Đ' -> "D"
      'ð' -> "d" ; 'Ð' -> "D"
      'þ' -> "th"; 'Þ' -> "TH"
      'ħ' -> "h" ; 'Ħ' -> "H"
      'ı' -> "i"
      _ -> Text.filter (not . isMark) (normalize NFKD (Text.singleton c))

-- | Whether 'asciiName' changes more of a name than its punctuation.
hasLetterOutsideAscii :: Text -> Bool
hasLetterOutsideAscii = Text.any (\c -> isAlphaNum c && not (isAscii c))

-- | Hyphens for the characters that are neither ASCII letters or digits nor
-- accepted by @keep@: one for a run of them, and none at either end.
hyphenate :: (Char -> Bool) -> Text -> Text
hyphenate keep =
  Text.intercalate "-" . filter (not . Text.null) . Text.splitOn "-"
    . Text.map (\c -> if (isAscii c && isAlphaNum c) || keep c then c else '-')

-- | Raw property name sanitization: replaces special characters with hyphens
-- and collapses consecutive hyphens. Does NOT truncate, and leaves everything
-- outside ASCII as it is, so the result is no property name yet.
-- Used for structural collision detection (so "foo bar" vs "foo-bar" still
-- collide, and "schön" vs "schon" do not).
sanitizePropertyNameRaw :: Text -> Text
sanitizePropertyNameRaw name =
  let s = hyphenate (\c -> c == '_' || not (isAscii c)) name
  in if Text.null s then "_unnamed" else s

-- | Sanitize a property name and truncate to 60 chars (leaves room for a
-- 4-char dedup suffix to bring the total within Anthropic's 64-char limit).
-- Drops any trailing hyphen left by truncation.
sanitizePropertyName :: Text -> Text
sanitizePropertyName = Text.dropWhileEnd (== '-') . asciiName "input" 60

-- | The same for a function's name, as it stands in a URL.
sanitizeFunctionName :: Text -> Text
sanitizeFunctionName = Text.dropWhileEnd (== '-') . asciiName "rule" 60

-- | The name of each function of a deployment in a URL: its sanitized name,
-- and where several functions share that one (@section 33D(1)@ and
-- @section 33D-1@), the sanitized name with a code made from the L4 name.
functionUrlNames :: [Text] -> Map Text Text
functionUrlNames names = Map.fromList
  [ (name, if Set.size sharing > 1 then withCode name else short)
  | (short, sharing) <- Map.toList $ Map.fromListWith Set.union
      [(sanitizeFunctionName name, Set.singleton name) | name <- names]
  , name <- Set.toList sharing
  ]
 where
  withCode name = Text.dropWhileEnd (== '-') (asciiName "rule" 53 name) <> "-" <> nameCode 6 name

-- | The functions that a name in a URL may mean: the one with exactly that L4
-- name, else the one with that URL name, else every one with that sanitized
-- name. Several mean that the caller has to say which.
resolveFunctionName :: Text -> [Text] -> [Text]
resolveFunctionName name names
  | name `elem` names = [name]
  | [match] <- [n | (n, url) <- Map.toList (functionUrlNames names), url == name] = [match]
  | otherwise = [n | n <- names, sanitizeFunctionName n == sanitizeFunctionName name]

-- | Deterministic code of @n@ hex digits for a name.
-- Tells names apart that are the same once sanitized.
-- Stable across runs so deployments are reproducible.
nameCode :: Int -> Text -> Text
nameCode n t =
  let h = Text.foldl' (\acc c -> (acc * 131 + fromEnum c) `mod` 16777259) 1 t :: Int
      s = showHex (h `mod` 16 ^ n) ""
  in Text.pack (replicate (n - length s) '0' ++ s)

-- | Map original property names → final unique sanitized names.
-- When two originals truncate to the same 60-char prefix, disambiguates each
-- with a hash suffix of the original (total ≤ 64 chars).
-- Structural collisions (e.g. "foo bar" and "foo-bar") still collide and
-- should be caught separately via 'validateNoSanitizationCollisions'.
sanitizePropertyNames :: [Text] -> Map Text Text
sanitizePropertyNames origs =
  let naive = [(o, sanitizePropertyName o) | o <- origs]
      groups :: Map Text [Text]
      groups = Map.fromListWith (flip (++)) [(s, [o]) | (o, s) <- naive]
  in Map.fromList $ concat
       [ case os of
           [o] -> [(o, s)]
           _   -> [(o, disambiguate s o) | o <- os]
       | (s, os) <- Map.toList groups
       ]
 where
  disambiguate s o =
    Text.dropWhileEnd (== '-') (Text.take 60 s) <> "-" <> nameCode 3 o

-- | Sanitize all property names in a Parameters schema for MCP.
-- Applies dedup at each object level (hash-suffix disambiguation) and
-- recurses into nested objects and array items.
sanitizeParameters :: Parameters -> Aeson.Value
sanitizeParameters (MkParameters props reqProps) =
  let nameMap = sanitizePropertyNames (Map.keys props)
      finalOf o = Map.findWithDefault (sanitizePropertyName o) o nameMap
  in Aeson.object
    [ "type" .= ("object" :: Text)
    , "properties" .= Aeson.object
        [ (Aeson.Key.fromText (finalOf k), sanitizeParameterValue (withOriginalName k v))
        | (k, v) <- Map.toList props
        ]
    , "required" .= map finalOf reqProps
    ]

-- | A parameter whose description starts with its L4 name, when the property
-- name does not say it: @input-3f2a10@ tells a model nothing about what to
-- fill in.
withOriginalName :: Text -> Parameter -> Parameter
withOriginalName name p
  | hasLetterOutsideAscii name =
      p { parameterDescription = Text.intercalate ": " (filter (not . Text.null) [name, p.parameterDescription]) }
  | otherwise = p

-- | Sanitize a Parameter value for MCP tool schemas.
-- Recursively rebuilds nested object properties with per-level dedup and
-- strips non-standard fields (alias, propertyOrder, x-l4-type).
sanitizeParameterValue :: Parameter -> Aeson.Value
sanitizeParameterValue p =
  let base = Aeson.KeyMap.delete "alias"
           $ Aeson.KeyMap.delete "propertyOrder"
           $ Aeson.KeyMap.delete "x-l4-type"
           $ Aeson.KeyMap.delete "x-sanitized-name"
           $ Aeson.KeyMap.delete "properties"
           $ Aeson.KeyMap.delete "items"
           $ Aeson.KeyMap.delete "required"
           $ Aeson.KeyMap.delete "oneOf"
           $ case Aeson.toJSON p of
               Aeson.Object o -> o
               _ -> Aeson.KeyMap.empty
      withProps = case p.parameterProperties of
        Just nested ->
          let nameMap = sanitizePropertyNames (Map.keys nested)
              finalOf o = Map.findWithDefault (sanitizePropertyName o) o nameMap
              propsVal = Aeson.object
                [ (Aeson.Key.fromText (finalOf k), sanitizeParameterValue (withOriginalName k v))
                | (k, v) <- Map.toList nested
                ]
              reqField = case p.parameterRequired of
                Just req -> Aeson.KeyMap.insert "required"
                              (Aeson.toJSON (map finalOf req))
                Nothing -> id
          in reqField $ Aeson.KeyMap.insert "properties" propsVal base
        Nothing | p.parameterType == "object" ->
          Aeson.KeyMap.insert "properties" (Aeson.object []) base
        Nothing -> base
      withItems = case p.parameterItems of
        Just items -> Aeson.KeyMap.insert "items" (sanitizeParameterValue items) withProps
        Nothing -> withProps
      -- the two forms of a type with a constructor that carries fields and one
      -- that carries none (MULLET)
      withOneOf = case p.parameterOneOf of
        Just members -> Aeson.KeyMap.insert "oneOf" (Aeson.toJSON (map sanitizeParameterValue members)) withItems
        Nothing -> withItems
  in Aeson.Object withOneOf

-- | The reserved argument that sets the presumption (U3 option A, bench ruling
-- 2026-11-17): the same name and values as @/evaluation@ and @l4 batch@.
presumptionKey :: Text
presumptionKey = "presumption"

-- | What @tools/list@ advertises for 'presumptionKey', on every function tool.
presumptionSchema :: Aeson.Value
presumptionSchema = Aeson.object
  [ "type" .= ("string" :: Text)
  , "enum" .= (["soft", "hard"] :: [Text])
  , "description" .= (Text.unwords
      [ "Optional. What to do with an input you leave out that the rule gives a default (TYPICALLY)."
      , "\"soft\" (the default): the rule uses its default, and the answer lists it under \"presumed\"."
      , "\"hard\": nothing is assumed for you, and a call that leaves out an input the rule needs is refused, naming it."
      , "Send \"hard\" when the answer must rest only on what you were told."
      ] :: Text)
  ]

-- | The input of a rule whose name, as @tools/list@ advertises it, is
-- 'presumptionKey': the name the switch would be shadowed by. Tested on the
-- sanitized name (the one a client sends), so @presumption@ and a name that
-- sanitizes to it, such as @presumption@ with a trailing space, both match.
presumptionCollision :: Parameters -> Maybe Text
presumptionCollision = inputSanitizedTo presumptionKey

-- | The input of a rule that a tool lists under the given name: the rule's own
-- spelling of the input whose sanitized name is it, if any. A tool is called with
-- the sanitized names, so a question of whether a key of a call is one of the
-- rule's inputs is asked of these and not of the rule's own spellings (an input
-- called @arguments?@ is the key @arguments@).
inputSanitizedTo :: Text -> Parameters -> Maybe Text
inputSanitizedTo name (MkParameters props _) =
  Maybe.listToMaybe
    [ orig | (orig, san) <- Map.toList (sanitizePropertyNames (Map.keys props)), san == name ]

-- | Build a reverse mapping from sanitized property names back to original L4 names.
-- Recursively includes entries from nested object properties and array items,
-- using the same dedup logic as 'sanitizeParameters'.
buildPropertyReverseMap :: Parameters -> Map Text Text
buildPropertyReverseMap (MkParameters props _) =
  buildNestedReverseMap props

-- | Recursively collect sanitized -> original name mappings from a property map.
buildNestedReverseMap :: Map Text Parameter -> Map Text Text
buildNestedReverseMap props =
  let nameMap = sanitizePropertyNames (Map.keys props)
      thisLevel = Map.fromList
        [ (san, orig)
        | (orig, san) <- Map.toList nameMap
        , san /= orig
        ]
  in thisLevel <> foldMap collectFromParameter (Map.elems props)
 where
  collectFromParameter :: Parameter -> Map Text Text
  collectFromParameter p =
    maybe mempty buildNestedReverseMap p.parameterProperties
    <> maybe mempty (maybe mempty buildNestedReverseMap . (.parameterProperties)) p.parameterItems
    <> maybe mempty (foldMap collectFromParameter) p.parameterOneOf

-- | Wrapper around 'FunctionSummary' whose 'ToJSON' instance enriches
-- the `parameters` and `returnSchema` fields with `x-sanitized-name`
-- annotations on every property. Used as the response type of the
-- function-schema endpoint so chat clients can resolve LLM-facing
-- sanitised keys back to original L4 names without re-implementing
-- the sanitisation algorithm.
newtype AnnotatedFunctionSummary = AnnotatedFunctionSummary FunctionSummary

instance Aeson.ToJSON AnnotatedFunctionSummary where
  toJSON (AnnotatedFunctionSummary fs) =
    let update k m = case Aeson.KeyMap.lookup k m of
          Nothing -> m
          Just v -> Aeson.KeyMap.insert k (annotateSanitizedNames v) m
    in case Aeson.toJSON fs of
      Aeson.Object o -> Aeson.Object (update "returnSchema" (update "parameters" o))
      v -> v

-- | Annotate every property in a JSON-encoded parameter schema with its
-- sanitised name, so the chat-side renderer can map between LLM-facing
-- payloads (which use sanitised keys) and the schema's original keys
-- without duplicating the sanitisation logic.
--
-- For each `properties` object encountered (at any depth), this walks
-- the keys, computes the deduplicated sanitised name via the same
-- 'sanitizePropertyNames' map the MCP exporter uses, and injects an
-- `x-sanitized-name` field into each child schema whenever the
-- sanitised form differs from the original key.
--
-- The function-schema endpoint applies this to `parameters` and
-- `returnSchema` before responding. MCP and OpenAPI strip the
-- annotation (it's redundant in MCP — keys are already sanitised —
-- and reserved for the render-meta surface in OpenAPI).
annotateSanitizedNames :: Aeson.Value -> Aeson.Value
annotateSanitizedNames (Aeson.Object obj) =
  let
    -- Recurse into well-known schema slots first so nested properties
    -- get their own per-level sanitisation map computed.
    update :: Aeson.Key.Key -> (Aeson.Value -> Aeson.Value) -> Aeson.KeyMap.KeyMap Aeson.Value -> Aeson.KeyMap.KeyMap Aeson.Value
    update k f m = case Aeson.KeyMap.lookup k m of
      Nothing -> m
      Just v -> Aeson.KeyMap.insert k (f v) m
    obj' = update "properties" annotatePropertiesObject obj
    obj'' = update "items" annotateSanitizedNames obj'
    obj''' = update "oneOf" annotateSanitizedNames obj''
  in Aeson.Object obj'''
annotateSanitizedNames (Aeson.Array arr) =
  Aeson.Array (fmap annotateSanitizedNames arr)
annotateSanitizedNames v = v

-- | Apply 'annotateSanitizedNames' to each child schema in a JSON
-- `properties` object, attaching `x-sanitized-name` to the children
-- whose key differs from its sanitised form.
annotatePropertiesObject :: Aeson.Value -> Aeson.Value
annotatePropertiesObject (Aeson.Object props) =
  let origKeys = map Aeson.Key.toText (Aeson.KeyMap.keys props)
      nameMap = sanitizePropertyNames origKeys
      annotateChild origKey child =
        let san = Map.findWithDefault (sanitizePropertyName origKey) origKey nameMap
            recursed = annotateSanitizedNames child
        in if san == origKey
             then recursed
             else case recursed of
               Aeson.Object o ->
                 Aeson.Object (Aeson.KeyMap.insert "x-sanitized-name" (Aeson.String san) o)
               other -> other
      pairs = [(k, annotateChild (Aeson.Key.toText k) v) | (k, v) <- Aeson.KeyMap.toList props]
  in Aeson.Object (Aeson.KeyMap.fromList pairs)
annotatePropertiesObject v = annotateSanitizedNames v

-- | Recursively remap keys in FnObject (and nested FnArray/FnObject) values
-- using the sanitized -> original reverse map.
remapFnLiteralKeys :: Map Text Text -> FnLiteral -> FnLiteral
remapFnLiteralKeys reverseMap = go
 where
  go (FnObject ps) = FnObject [(Map.findWithDefault k k reverseMap, go v) | (k, v) <- ps]
  go (FnArray vs) = FnArray (map go vs)
  go other = other

-- | Remap both top-level argument keys and nested FnLiteral object keys.
remapArguments :: Map Text Text -> [(Text, Maybe FnLiteral)] -> [(Text, Maybe FnLiteral)]
remapArguments reverseMap args =
  [ (Map.findWithDefault k k reverseMap, fmap (remapFnLiteralKeys reverseMap) v)
  | (k, v) <- args
  ]

-- ----------------------------------------------------------------------------
-- Error text sanitization
-- ----------------------------------------------------------------------------

-- | Replace original L4 field names with their sanitized equivalents in error text.
-- The reverseMap is sanitized->original; we invert it to find originals and replace
-- them with their sanitized form. Replaces longer names first to avoid partial matches.
sanitizeFieldNamesInText :: Map Text Text -> Text -> Text
sanitizeFieldNamesInText reverseMap text =
  let -- Invert: original -> sanitized (only where they differ)
      forwardPairs = [(original, sanitized)
                     | (sanitized, original) <- Map.toList reverseMap
                     , sanitized /= original]
      -- Sort by descending length to replace longer names first
      sorted = List.sortOn (negate . Text.length . fst) forwardPairs
  in foldl' (\t (original, sanitized) -> Text.replace original sanitized t) text sorted

-- ----------------------------------------------------------------------------
-- Collision detection
-- ----------------------------------------------------------------------------

-- | Validate that no two property names in a Parameters schema collide after
-- sanitization. Returns a list of collision descriptions (empty = no collisions).
-- Checks recursively into nested object properties and array items.
validateNoSanitizationCollisions :: Text -> Parameters -> [Text]
validateNoSanitizationCollisions context (MkParameters props _) =
  checkPropertyMap context props

-- | Check a property map for sanitization collisions, recursing into nested types.
checkPropertyMap :: Text -> Map Text Parameter -> [Text]
checkPropertyMap context props =
  let keys = Map.keys props
      sanitizedPairs = [(k, sanitizePropertyNameRaw k) | k <- keys]
      -- Group by sanitized name
      groups = Map.fromListWith (++) [(san, [orig]) | (orig, san) <- sanitizedPairs]
      -- Find groups with more than one original name
      collisions =
        [ "In " <> context <> ": field names " <> showNames origs
          <> " all sanitize to '" <> san <> "'"
        | (san, origs) <- Map.toList groups
        , length origs > 1
        ]
      -- Recurse into nested properties
      nestedCollisions = concatMap (checkParameter context) (Map.toList props)
  in collisions ++ nestedCollisions
 where
  showNames names = Text.intercalate ", " ["'" <> n <> "'" | n <- names]

-- | Check a single parameter's nested properties for collisions.
checkParameter :: Text -> (Text, Parameter) -> [Text]
checkParameter parentContext (fieldName, p) =
  let nestedContext = parentContext <> "." <> fieldName
  in maybe [] (checkPropertyMap nestedContext) p.parameterProperties
     ++ maybe [] (\items ->
          maybe [] (checkPropertyMap (nestedContext <> "[]")) items.parameterProperties
        ) p.parameterItems
     ++ maybe [] (concatMap (\m -> maybe [] (checkPropertyMap nestedContext) m.parameterProperties)) p.parameterOneOf
