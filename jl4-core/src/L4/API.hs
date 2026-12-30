{-# LANGUAGE CPP #-}
-- | Pure L4 API layer with optional JavaScript FFI exports.
--
-- This module provides pure Haskell functions for all L4 language features.
-- These functions are available for testing on all platforms.
-- When compiled for the WASM backend, they are also exported via JavaScript FFI.
--
-- The TypeScript bridge in @ts-apps/jl4-web/src/lib/wasm/wasm-bridge.ts@
-- calls these functions and expects JSON-encoded responses.
--
-- @since 0.1
module L4.API
  (
    -- * API Functions
    -- These functions are available for testing on all platforms.
    -- On WASM, they are also exported via JavaScript FFI.
    l4Check
  , l4Hover
  , l4Completions
  , l4SemanticTokens
  , l4Eval
  , l4EvalResultsWith
  , l4VisualizeByName
  , l4StateGraphByName
  , l4CodeLenses
  , l4EvalDirective
  , l4Definition
  , l4References
  , l4Ontology
    -- * For the prover (jl4-wasm's ProveWasm)
  , proveInputFromSource
  ) where

import Base
import qualified Base.Text as Text
import qualified Data.Aeson as Aeson
import Data.Aeson ((.=))
import qualified Data.Text.Lazy as LazyText
import qualified Data.Text.Lazy.Encoding as LazyText
import qualified Data.List as List
import qualified Data.Vector as Vector

import L4.Lexer (execLexer, PosToken(..), TokenType(..), TLiterals(..), TSpaces(..), TIdentifiers(..))

import L4.Annotation (HasSrcRange(..), rangeOfNode)
import L4.Parser.SrcSpan (SrcRange(..), SrcPos(..), SrcSpan(..))
import L4.Parser.AnnotationWarning (annotationWarningMessage, annotationWarningSpan)
import qualified L4.Parser.ResolveAnnotation as Resolve
import L4.TypeCheck (severity, prettyCheckErrorWithContext, applyFinalSubstitution)
import L4.TypeCheck.Types (CheckResult(..), CheckErrorWithContext(..), Severity(..), Substitution)
import L4.Print (prettyLayout, prettyLayoutNF, prettyTypeForDisplay, ConstructorFieldNames, extractConstructorFieldNames)
import L4.Syntax (Info(..), Type'(..), Resolved, OptionallyNamedType(..), TopDecl(..), Module(..), Section(..), directiveLabel)
import L4.Diagnostic (evalResultSeverity)
import qualified L4.Diagnostic as Diagnostic
import L4.Annotation (emptyAnno)
import qualified L4.Utils.IntervalMap as IV
import qualified L4.EvaluateLazy as EL
import L4.EvaluateLazy.Machine (prettyEvalException, prettyRefusal)

import L4.TracePolicy (lspDefaultPolicy)
import L4.EvaluateLazy.GraphVizOptions (defaultGraphVizOptions)
import qualified L4.Viz.Ladder as Ladder
import qualified L4.StateGraph.Lens as SGLens
import L4.FindDefinition (findDefinition)
import L4.FindReferences (findReferences)
import L4.Prove.Engine (ProveInput(..))

-- Import resolution (VFS + embedded libs)
import L4.API.CheckedSource (CheckedSource(..), checkedSource)
import L4.API.VirtualFS (checkLocatedAs, checkWithImports, emptyVFS, TypeCheckWithDepsResult(..), ResolvedImport(..))
import L4.Import.Resolution (extractImportNames)
import qualified Data.Map.Strict as Map
import qualified L4.Export as Export
import qualified L4.Export.Shape as Shape
import qualified L4.Evaluate.ValueLazy as ValLazy
import qualified L4.Ontology as Ontology


#if defined(wasm32_HOST_ARCH)
import GHC.Wasm.Prim (JSString(..), fromJSString, toJSString)
import L4.API.CheckedSource (editorSource)
#endif

-- ----------------------------------------------------------------------------
-- Core API Functions
-- ----------------------------------------------------------------------------

-- | Parse and type-check L4 source code with import resolution.
--
-- Returns a JSON array of diagnostics in LSP format:
--
-- @
-- [
--   {
--     "range": { "start": { "line": 0, "character": 0 }, "end": { "line": 0, "character": 10 } },
--     "severity": 1,
--     "message": "Error message",
--     "source": "l4"
--   }
-- ]
-- @
--
-- Severity values: 1=Error, 2=Warning, 3=Info, 4=Hint
--
-- This uses the shared import resolution from 'L4.Import.Resolution':
-- - Embedded core libraries (prelude, math, etc.) are available
-- - User-provided files can be added via VFS (future enhancement)
l4Check :: Text -> Text
l4Check = l4CheckOf . checkedSource

l4CheckOf :: CheckedSource -> Text
l4CheckOf source =
  -- Use checkWithImports for full import resolution support
  case source.check of
    Left (mRange, errors) ->
      -- Import/parse errors
      encodeJson $ Vector.fromList $ map (importErrorToDiagnostic mRange) errors
    Right result ->
      -- Type check errors (if any), the parser's annotation warnings, and the
      -- export check, which the language server reports too: without them a
      -- wording that L4 reads differently from how it was written changes with
      -- no message here, and an @export that l4 check refuses looks clean.
      let diagnostics =
            map checkErrorToDiagnostic result.tcdErrors
              <> map annotationWarningToDiagnostic result.tcdAnnotationWarnings
              <> map exportErrorToDiagnostic (exportErrorsOf result)
      in encodeJson $ Vector.fromList diagnostics

-- | Get hover information at a position.
--
-- Returns JSON-encoded hover info or "null" if nothing to show.
--
-- @
-- {
--   "contents": { "kind": "markdown", "value": "..." },
--   "range": { "start": { "line": 0, "character": 0 }, "end": { "line": 0, "character": 5 } }
-- }
-- @
l4Hover :: Text -> Int -> Int -> Text
l4Hover = l4HoverOf . checkedSource

l4HoverOf :: CheckedSource -> Int -> Int -> Text
l4HoverOf source line col =
  let pos = MkSrcPos { line = line + 1, column = col + 1 }  -- Convert 0-indexed to 1-indexed
  in case source.check of
    Left _errors ->
      "null"
    Right result ->
      -- Create a CheckResult structure for the lookup function
      let checkResult = MkCheckResult
            { program = result.tcdModule
            , errors = result.tcdErrors
            , substitution = result.tcdSubstitution
            , environment = result.tcdEnvironment
            , entityInfo = result.tcdEntityInfo
            , mixfixRegistry = result.tcdMixfixRegistry
            , infoMap = result.tcdInfoMap
            , scopeMap = result.tcdScopeMap
            , nlgMap = result.tcdNlgMap
            , descMap = result.tcdDescMap
            , sectionPaths = result.tcdSectionPaths
            , operatorInputs = result.tcdOperatorInputs
            , implicitReaders = result.tcdImplicitReaders
            , untypedAssumeReaders = result.tcdUntypedAssumeReaders
            , inputDefaults = result.tcdInputDefaults
            }
      -- Use the URI from type checking result to ensure infoMap lookup works
      in case lookupInfoAtPos result.tcdUri pos checkResult of
        Nothing -> "null"
        Just hover -> encodeJson hover

-- | Get completion suggestions at a position.
--
-- Returns a JSON array of completion items:
--
-- @
-- [
--   { "label": "DECIDE", "kind": 14, "detail": "Keyword" },
--   { "label": "GIVEN", "kind": 14, "detail": "Keyword" }
-- ]
-- @
l4Completions :: Text -> Int -> Int -> Text
l4Completions _source _line _col =
  -- For now, return basic L4 keywords
  -- TODO: Implement context-aware completions based on scope
  encodeJson $ Vector.fromList
    [ completionItem "DECIDE" 14 "Define a computed value"
    , completionItem "GIVEN" 14 "Declare function parameters"
    , completionItem "GIVETH" 14 "Declare return type"
    , completionItem "ASSUME" 14 "Declare an assumed value"
    , completionItem "DECLARE" 14 "Declare a data type"
    , completionItem "IF" 14 "Conditional expression"
    , completionItem "THEN" 14 "Then branch"
    , completionItem "ELSE" 14 "Else branch"
    , completionItem "AND" 14 "Boolean conjunction"
    , completionItem "OR" 14 "Boolean disjunction"
    , completionItem "NOT" 14 "Boolean negation"
    , completionItem "IS" 14 "Equality/definition"
    , completionItem "MEANS" 14 "Definition"
    , completionItem "TRUE" 14 "Boolean literal"
    , completionItem "FALSE" 14 "Boolean literal"
    , completionItem "WHERE" 14 "Local definitions"
    , completionItem "LET" 14 "Local binding"
    , completionItem "IN" 14 "Expression body"
    , completionItem "CONSIDER" 14 "Pattern matching"
    , completionItem "WHEN" 14 "Pattern case"
    , completionItem "OTHERWISE" 14 "Default case"
    ]
  where
    completionItem :: Text -> Int -> Text -> Aeson.Value
    completionItem label kind detail = Aeson.object
      [ "label" .= label
      , "kind" .= kind
      , "detail" .= detail
      ]

-- | Get semantic tokens for syntax highlighting.
--
-- Returns delta-encoded token data as per LSP specification.
--
-- @
-- { "data": [0, 0, 6, 0, 0, 1, 0, 5, 1, 0, ...] }
-- @
--
-- Each token is encoded as 5 integers:
-- - deltaLine: line offset from previous token
-- - deltaStartChar: character offset from previous token (or line start)
-- - length: token length
-- - tokenType: index into legend
-- - tokenModifiers: bitmask of modifiers
l4SemanticTokens :: Text -> Text
l4SemanticTokens source =
  let uri = toNormalizedUri (Uri "file:///wasm-input.l4")
  in case execLexer uri source of
    Left _lexErrors ->
      encodeJson $ Aeson.object ["data" .= ([] :: [Int])]
    Right tokens ->
      let encodedTokens = encodeSemanticTokens tokens
      in encodeJson $ Aeson.object ["data" .= encodedTokens]

-- | Evaluate L4 source code and return the results of all #EVAL directives.
--
-- Returns a JSON array of evaluation results:
--
-- @
-- [
--   {
--     "range": { "start": { "line": 0, "character": 0 }, "end": { "line": 0, "character": 10 } },
--     "result": "42",
--     "success": true,
--     "severity": 3
--   }
-- ]
-- @
--
-- A result's @success@ is @true@ for an answer and a satisfied assertion,
-- @false@ for a failed assertion and an evaluation that raised, and @null@
-- for a refusal, which is neither. Its @severity@ is the one the editor shows
-- it with ('evalResultSeverity'): 1=Error, 2=Warning, 3=Info.
--
-- If there are parse or type errors, returns diagnostics instead.
l4Eval :: Text -> IO Text
l4Eval = l4EvalOf . checkedSource

l4EvalOf :: CheckedSource -> IO Text
l4EvalOf source =
  case source.check of
    Left (mRange, errors) ->
      -- Return import/parse errors as diagnostics
      pure $ encodeJson $ Aeson.object
        [ "success" .= False
        , "diagnostics" .= Vector.fromList (map (importErrorToDiagnostic mRange) errors)
        ]
    Right result ->
      -- Only fail on actual errors: SInfo items (e.g. #CHECK type annotations)
      -- are informational, and SWarn items (exhaustiveness, the ASSUME
      -- deprecation) are warnings the checker has already decided do not
      -- block. Keying this on "not SInfo" made every warning fatal here while
      -- the LSP, `l4 check` and the service all let the file through.
      let actualErrors = filter (\e -> severity e == SError) result.tcdErrors
      in if not (null actualErrors)
        then
          -- Return type check errors as diagnostics
          pure $ encodeJson $ Aeson.object
            [ "success" .= False
            , "diagnostics" .= Vector.fromList (map checkErrorToDiagnostic actualErrors)
            ]
        else do
          -- First, evaluate all imported modules to build up the evaluation environment
          -- safe mode = True; the counted budgets, as in every editor
          -- (smucclaw/l4-ide#1075, ruling L2)
          evalConfig0 <- EL.withCountedBudgets <$> EL.resolveEvalConfigWithSafeMode Nothing (lspDefaultPolicy defaultGraphVizOptions) True
          -- This surface prints no ledger row (see 'evalResultToJson'), so it
          -- does not force the rows for display. Assumed, not ruled.
          let evalConfig = evalConfig0 { EL.ledgerDisplay = EL.LedgerNotShown }
          
          -- Evaluate each import and collect their environments
          -- We evaluate in order (dependencies first)
          importEnv <- evaluateImports evalConfig result.tcdResolvedImports
          
          -- Now evaluate the main module with the combined import environment
          (_env, results) <- EL.execEvalModuleWithEnv evalConfig result.tcdEntityInfo importEnv result.tcdModule
          let conFields = extractConstructorFieldNames result.tcdEntityInfo
          pure $ encodeJson $ Aeson.object
            [ "success" .= True
            , "results" .= Vector.fromList (map (evalResultToJson conFields) results)
            ]

-- | Check and evaluate a source, and give what "L4.Prove.Engine" reads of it,
-- with the evaluator configuration of 'l4Eval' (safe mode, counted budgets).
-- 'Left' is the diagnostics of a source that does not check. The module name is
-- the file's, without its extension: the report names positions by it.
proveInputFromSource :: Text -> Text -> IO (Either [Aeson.Value] (EL.EvalConfig, ProveInput))
proveInputFromSource moduleName source =
  case checkLocatedAs emptyVFS moduleName source of
    Left (mRange, errors) -> pure (Left (map (importErrorToDiagnostic mRange) errors))
    Right result
      | actualErrors@(_ : _) <- filter (\e -> severity e == SError) result.tcdErrors ->
          pure (Left (map checkErrorToDiagnostic actualErrors))
      | otherwise -> do
          evalConfig0 <- EL.withCountedBudgets <$> EL.resolveEvalConfigWithSafeMode Nothing (lspDefaultPolicy defaultGraphVizOptions) True
          let evalConfig = evalConfig0 { EL.ledgerDisplay = EL.LedgerNotShown }
              imports = map (.riTypeChecked) result.tcdResolvedImports
          importEnv <- evaluateImports evalConfig result.tcdResolvedImports
          (_env, results) <- EL.execEvalModuleWithEnv evalConfig result.tcdEntityInfo importEnv result.tcdModule
          pure $ Right
            ( evalConfig
            , ProveInput
                { piModule = result.tcdModule
                , piImports = map (.program) imports
                , piEntityInfo = result.tcdEntityInfo
                , piAllEntityInfo = result.tcdEntityInfo <> foldMap (.entityInfo) imports
                , piInfos = filter (\e -> severity e /= SError) result.tcdErrors
                , piSubstitution = result.tcdSubstitution
                , piEvaluations = results
                , piImportEnv = importEnv
                }
            )

-- | Evaluate a specific directive at a given source position.
--
-- Returns JSON-encoded DirectiveResult, whose @success@ is the one 'l4Eval'
-- gives the directive:
-- @
-- {
--   "directiveType": "#EVAL",
--   "prettyText": "\"String\"",
--   "success": true,
--   "structuredValue": "String"
-- }
-- @
--
-- Or an error:
-- @
-- { "error": "No directive result found at the given position" }
-- @
l4EvalDirective :: Text -> Int -> Int -> Text -> IO Text
l4EvalDirective = l4EvalDirectiveOf . checkedSource

l4EvalDirectiveOf :: CheckedSource -> Int -> Int -> Text -> IO Text
l4EvalDirectiveOf source line col directiveType =
  case source.check of
    Left _errors ->
      pure $ encodeJson $ Aeson.object
        [ "error" .= ("Parse/import errors prevent evaluation" :: Text) ]
    Right result -> do
      evalConfig0 <- EL.withCountedBudgets <$> EL.resolveEvalConfigWithSafeMode Nothing (lspDefaultPolicy defaultGraphVizOptions) True
      -- Likewise no ledger row is printed here; see 'l4Eval'.
      let evalConfig = evalConfig0 { EL.ledgerDisplay = EL.LedgerNotShown }
      importEnv <- evaluateImports evalConfig result.tcdResolvedImports
      (_env, results) <- EL.execEvalModuleWithEnv evalConfig result.tcdEntityInfo importEnv result.tcdModule
      let conFields = extractConstructorFieldNames result.tcdEntityInfo
          targetPos = MkSrcPos line col
          matchesPos (EL.MkEvalDirectiveResult rng _ _ _ _ _ _ _) = fmap (.start) rng == Just targetPos
          matchingResult = List.find matchesPos results
      case matchingResult of
        Nothing ->
          pure $ encodeJson $ Aeson.object
            [ "error" .= ("No directive result found at the given position" :: Text) ]
        Just (EL.MkEvalDirectiveResult mRange res _mtrace _ledger _notes _ _ dated) ->
          -- `range` mirrors the LSP-server shape: 1-indexed SrcPos
          -- objects {line, column}. The WASM eval path never lacks
          -- a range in practice (we matched on it above), but we
          -- guard with a zero range to keep the contract total.
          let rangeJson = case mRange of
                Just (MkSrcRange (MkSrcPos sl sc) (MkSrcPos el ec) _ _) ->
                  Aeson.object
                    [ "start" .= Aeson.object ["line" .= sl, "column" .= sc]
                    , "end"   .= Aeson.object ["line" .= el, "column" .= ec]
                    ]
                Nothing ->
                  Aeson.object
                    [ "start" .= Aeson.object ["line" .= line, "column" .= col]
                    , "end"   .= Aeson.object ["line" .= line, "column" .= col]
                    ]
          in pure $ encodeJson $ Aeson.object $
            [ "directiveType" .= directiveType
            -- a dated trace's residual with its deadlines as dates (Time Units U4)
            , "prettyText" .= EL.datedOr (prettyEvalResult conFields) dated res
            , "success" .= case res of
                EL.Assertion EL.Holds            -> Aeson.toJSON True
                EL.Assertion EL.Fails            -> Aeson.toJSON False
                EL.Assertion (EL.FailsBecause _) -> Aeson.toJSON False
                -- NOT False: a refusal is not a negative verdict. Reporting it
                -- as one is exactly the laundering REFUSE exists to prevent.
                EL.Assertion (EL.Refused _)      -> Aeson.Null
                EL.Assertion (EL.Errored _)      -> Aeson.toJSON False
                -- NOT False either: an undetermined assertion has no verdict
                -- yet; what it waits on is under "undetermined"
                EL.Assertion (EL.Undetermined _) -> Aeson.Null
                EL.Reduction _ -> Aeson.Null
            , "structuredValue" .= case res of
                EL.Assertion EL.Holds               -> Aeson.toJSON True
                EL.Assertion EL.Fails               -> Aeson.toJSON False
                EL.Assertion (EL.FailsBecause _)    -> Aeson.toJSON False
                EL.Assertion (EL.Refused _)         -> Aeson.Null
                EL.Assertion (EL.Errored _)         -> Aeson.Null
                EL.Reduction (EL.ReducedErrored _)  -> Aeson.Null
                EL.Reduction (EL.ReducedRefused _)  -> Aeson.Null
                EL.Assertion (EL.Undetermined _)    -> Aeson.Null
                EL.Reduction (EL.ReducedUndetermined _) -> Aeson.Null
                EL.Reduction (EL.Reduced nf)        -> Aeson.toJSON (prettyLayoutNF conFields nf)
            , "range" .= rangeJson
            ]
            -- what an undetermined result waits on (UNKNOWN-EVALUATION-SPEC
            -- §4.7.4), only for one, so every other object is unchanged
            <> [ "undetermined" .= u | Just u <- [EL.undeterminedJson res] ]

-- | Evaluate each module the source imports, directly or through another, on
-- top of the modules it imports in turn, as the language server does
-- (@GetLazyEvaluationDependenciesFile@ in "LSP.L4.Rules"), each once; and give
-- the environment of them all. A module evaluated on an empty environment
-- cannot call into its own imports: a library that imports the prelude would
-- then fail at run time with "fromMaybe is not in scope".
evaluateImports :: EL.EvalConfig -> [ResolvedImport] -> IO ValLazy.Environment
evaluateImports evalConfig imports =
  mconcat . Map.elems <$> foldM visit Map.empty (map (.riModuleName) imports)
 where
  byName = Map.fromList [(ri.riModuleName, ri) | ri <- imports]
  -- the environment of a module and of every module beneath it
  visit done n
    | Map.member n done = pure done
    | Just ri <- Map.lookup n byName = do
        let deps = extractImportNames ri.riParsed
        done' <- foldM visit done deps
        let depEnv = mconcat [e | d <- deps, Just e <- [Map.lookup d done']]
        (own, _) <- EL.execEvalModuleWithEnv evalConfig ri.riTypeChecked.entityInfo depEnv ri.riTypeChecked.program
        pure (Map.insert n (own <> depEnv) done')
    | otherwise = pure done

-- | Evaluate every directive of a module in safe mode, with the language
-- server's policy, under the configuration @change@ makes of that one, and give
-- the results themselves, not their JSON, with the names of the fields of each
-- record. 'Left' holds the messages of a module that does not parse or
-- type-check.
--
-- 'l4Eval' starts from the same configuration and adds the counted budgets
-- ('EL.withCountedBudgets') and 'EL.LedgerNotShown'. This function adds neither,
-- so with 'id' a module is evaluated with no budget.
--
-- For @BreachJsonSpec@, which writes the results as JSON (with 'id'). No
-- surface calls it.
l4EvalResultsWith
  :: (EL.EvalConfig -> EL.EvalConfig)
  -> Text
  -> IO (Either [Text] (ConstructorFieldNames, [EL.EvalDirectiveResult]))
l4EvalResultsWith change source =
  case checkWithImports emptyVFS source of
    Left errors -> pure (Left errors)
    Right result -> case filter (\e -> severity e == SError) result.tcdErrors of
      errs@(_ : _) -> pure (Left (concatMap prettyCheckErrorWithContext errs))
      [] -> do
        evalConfig <- change <$> EL.resolveEvalConfigWithSafeMode Nothing (lspDefaultPolicy defaultGraphVizOptions) True
        importEnv <- evaluateImports evalConfig result.tcdResolvedImports
        (_env, results) <- EL.execEvalModuleWithEnv evalConfig result.tcdEntityInfo importEnv result.tcdModule
        pure (Right (extractConstructorFieldNames result.tcdEntityInfo, results))

-- | The Ontology view of the web editor: the file's types and the actors of its
-- PARTY clauses, with what it imports. Everything a web editor file imports is
-- a library. A file with errors still answers, with what checked (@ok@ false);
-- one whose imports fail answers with the error alone.
l4Ontology :: Text -> Text
l4Ontology = l4OntologyOf . checkedSource

l4OntologyOf :: CheckedSource -> Text
l4OntologyOf source = case source.check of
  Left (_, errs) -> encodeJson $ Aeson.object
    [ "ok" .= False, "error" .= Text.intercalate "\n" errs ]
  Right result -> encodeJson $ Aeson.object
    [ "ok" .= result.tcdSuccess
    , "ontology" .= Ontology.extractOntology
        ( Ontology.MkOntologyModule Ontology.RootModule result.tcdModule
            : [ Ontology.MkOntologyModule Ontology.LibraryModule ri.riTypeChecked.program
              | ri <- nubOrdOn (.riUri) result.tcdResolvedImports ] )
    ]

-- ----------------------------------------------------------------------------
-- JavaScript FFI Exports (WASM backend only)
-- ----------------------------------------------------------------------------

#if defined(wasm32_HOST_ARCH)

-- | Parse and type-check L4 source code.
foreign export javascript "l4_check"
  js_l4_check :: JSString -> IO JSString

js_l4_check :: JSString -> IO JSString
js_l4_check source = do
  checked <- editorSource $ Text.pack $ fromJSString source
  pure $ toJSString $ Text.unpack $ l4CheckOf checked

-- | Get hover information at a position.
foreign export javascript "l4_hover"
  js_l4_hover :: JSString -> Int -> Int -> IO JSString

js_l4_hover :: JSString -> Int -> Int -> IO JSString
js_l4_hover source line col = do
  checked <- editorSource $ Text.pack $ fromJSString source
  pure $ toJSString $ Text.unpack $ l4HoverOf checked line col

-- | Get completion suggestions at a position.
foreign export javascript "l4_completions"
  js_l4_completions :: JSString -> Int -> Int -> IO JSString

js_l4_completions :: JSString -> Int -> Int -> IO JSString
js_l4_completions source line col = pure $ toJSString $ Text.unpack $ l4Completions (Text.pack $ fromJSString source) line col

-- | Get semantic tokens for syntax highlighting.
foreign export javascript "l4_semantic_tokens"
  js_l4_semantic_tokens :: JSString -> IO JSString

js_l4_semantic_tokens :: JSString -> IO JSString
js_l4_semantic_tokens source = pure $ toJSString $ Text.unpack $ l4SemanticTokens $ Text.pack $ fromJSString source

-- | Evaluate L4 source code.
foreign export javascript "l4_eval"
  js_l4_eval :: JSString -> IO JSString

js_l4_eval :: JSString -> IO JSString
js_l4_eval source = do
  checked <- editorSource $ Text.pack $ fromJSString source
  toJSString . Text.unpack <$> l4EvalOf checked

-- | Evaluate a specific directive at a position.
foreign export javascript "l4_eval_directive"
  js_l4_eval_directive :: JSString -> Int -> Int -> JSString -> IO JSString

js_l4_eval_directive :: JSString -> Int -> Int -> JSString -> IO JSString
js_l4_eval_directive source line col directiveType = do
  checked <- editorSource $ Text.pack $ fromJSString source
  toJSString . Text.unpack <$> l4EvalDirectiveOf checked line col (Text.pack $ fromJSString directiveType)

-- | Generate ladder diagram visualization for a specific function by name.
foreign export javascript "l4_visualize_by_name"
  js_l4_visualize_by_name :: JSString -> JSString -> Int -> JSString -> Bool -> IO JSString

js_l4_visualize_by_name :: JSString -> JSString -> Int -> JSString -> Bool -> IO JSString
js_l4_visualize_by_name source uri version functionName simplify = do
  checked <- editorSource $ Text.pack $ fromJSString source
  pure $ toJSString $ Text.unpack $ l4VisualizeByNameOf checked (Text.pack $ fromJSString uri) version (Text.pack $ fromJSString functionName) simplify

-- | Render the state graph of a specific regulative rule by name, as DOT.
foreign export javascript "l4_state_graph_by_name"
  js_l4_state_graph_by_name :: JSString -> JSString -> IO JSString

js_l4_state_graph_by_name :: JSString -> JSString -> IO JSString
js_l4_state_graph_by_name source functionName = pure $ toJSString $ Text.unpack $
  l4StateGraphByName (Text.pack $ fromJSString source) (Text.pack $ fromJSString functionName)

-- | Get code lenses for all visualizable DECIDE rules.
foreign export javascript "l4_code_lenses"
  js_l4_code_lenses :: JSString -> JSString -> Int -> IO JSString

js_l4_code_lenses :: JSString -> JSString -> Int -> IO JSString
js_l4_code_lenses source uri version = do
  checked <- editorSource $ Text.pack $ fromJSString source
  pure $ toJSString $ Text.unpack $ l4CodeLensesOf checked (Text.pack $ fromJSString uri) version

-- | Go to definition at a position.
foreign export javascript "l4_definition"
  js_l4_definition :: JSString -> Int -> Int -> IO JSString

js_l4_definition :: JSString -> Int -> Int -> IO JSString
js_l4_definition source line col = do
  checked <- editorSource $ Text.pack $ fromJSString source
  pure $ toJSString $ Text.unpack $ l4DefinitionOf checked line col

-- | Find all references at a position.
foreign export javascript "l4_references"
  js_l4_references :: JSString -> Int -> Int -> IO JSString

js_l4_references :: JSString -> Int -> Int -> IO JSString
js_l4_references source line col = do
  checked <- editorSource $ Text.pack $ fromJSString source
  pure $ toJSString $ Text.unpack $ l4ReferencesOf checked line col

-- | The Ontology view: types, and the actors of PARTY clauses.
foreign export javascript "l4_ontology"
  js_l4_ontology :: JSString -> IO JSString

js_l4_ontology :: JSString -> IO JSString
js_l4_ontology source = do
  checked <- editorSource $ Text.pack $ fromJSString source
  pure $ toJSString $ Text.unpack $ l4OntologyOf checked

#endif

-- ----------------------------------------------------------------------------
-- Helper Functions
-- ----------------------------------------------------------------------------

-- | Encode a value to JSON text.
encodeJson :: Aeson.ToJSON a => a -> Text
encodeJson = LazyText.toStrict . LazyText.decodeUtf8 . Aeson.encode

-- | Convert an import/resolution error to an LSP diagnostic, on the @IMPORT@ it
-- belongs to when that is known, else at the start of the file.
importErrorToDiagnostic :: Maybe SrcRange -> Text -> Aeson.Value
importErrorToDiagnostic mRange errMsg =
  Aeson.object
    [ "range" .= maybe defaultRangeJson rangeToJson mRange
    , "severity" .= (1 :: Int)  -- Error
    , "message" .= errMsg
    , "source" .= ("l4" :: Text)
    ]

-- | The start of the file, for a diagnostic with no range of its own.
defaultRangeJson :: Aeson.Value
defaultRangeJson = Aeson.object
  [ "start" .= Aeson.object ["line" .= (0 :: Int), "character" .= (0 :: Int)]
  , "end" .= Aeson.object ["line" .= (0 :: Int), "character" .= (0 :: Int)]
  ]

-- | Convert a type check error to an LSP diagnostic.
checkErrorToDiagnostic :: CheckErrorWithContext -> Aeson.Value
checkErrorToDiagnostic err =
  Aeson.object
    [ "range" .= rangeToJson (errorRange err)
    , "severity" .= severityToInt (severity err)
    , "message" .= Text.intercalate "\n" (prettyCheckErrorWithContext err)
    , "source" .= ("l4" :: Text)
    ]

-- | What the export check says of a file. As in the language server's
-- @ExportCheck@ and the service's deploy gate, a file that does not type-check
-- is not asked what its exports take and give back.
exportErrorsOf :: TypeCheckWithDepsResult -> [Export.ExportError]
exportErrorsOf result
  | result.tcdSuccess = Export.checkExports (Shape.shapeEnvFromDeclares declares result.tcdEntityInfo) imported result.tcdModule
  | otherwise = []
 where
  imported = map (.riTypeChecked.program) result.tcdResolvedImports
  declares = foldMap Shape.moduleDeclares (result.tcdModule : imported)

-- | Convert a problem with an @\@export@ to an LSP diagnostic, with the source
-- the language server gives it.
exportErrorToDiagnostic :: Export.ExportError -> Aeson.Value
exportErrorToDiagnostic err =
  Aeson.object
    [ "range" .= maybe defaultRangeJson rangeToJson (Export.exportErrorRange err)
    , "severity" .= severityToInt (Export.exportErrorSeverity err)
    , "message" .= Text.intercalate "\n" (Export.prettyExportError err)
    , "source" .= ("export" :: Text)
    ]

-- | Convert a parser annotation warning to an LSP diagnostic, in the words
-- the language server uses ('annotationWarningMessage').
annotationWarningToDiagnostic :: Resolve.Warning -> Aeson.Value
annotationWarningToDiagnostic warn =
  Aeson.object
    [ "range" .= spanToJson (annotationWarningSpan warn)
    , "severity" .= (2 :: Int)  -- Warning
    , "message" .= annotationWarningMessage warn
    , "source" .= ("parser" :: Text)
    ]
  where
    spanToJson = \ case
      Just sp -> Aeson.object [ "start" .= posToJson sp.start, "end" .= posToJson sp.end ]
      Nothing -> Aeson.object [ "start" .= posToJson (MkSrcPos 1 1), "end" .= posToJson (MkSrcPos 1 1) ]

-- | Get the source range for an error, with a default fallback.
errorRange :: CheckErrorWithContext -> SrcRange
errorRange err = fromMaybe defaultRange (rangeOf err)
  where
    defaultRange = MkSrcRange
      { start = MkSrcPos 1 1
      , end = MkSrcPos 1 1
      , moduleUri = toNormalizedUri (Uri "file:///wasm-input.l4")
      , length = 0
      }

-- | Convert a SrcRange to JSON (LSP Range format, 0-indexed).
rangeToJson :: SrcRange -> Aeson.Value
rangeToJson range = Aeson.object
  [ "start" .= posToJson range.start
  , "end" .= posToJson range.end
  ]

-- | Convert a SrcPos to JSON (LSP Position format, 0-indexed).
posToJson :: SrcPos -> Aeson.Value
posToJson pos = Aeson.object
  [ "line" .= (pos.line - 1)        -- Convert 1-indexed to 0-indexed
  , "character" .= (pos.column - 1)  -- Convert 1-indexed to 0-indexed
  ]

-- | Convert severity to LSP DiagnosticSeverity integer.
severityToInt :: Severity -> Int
severityToInt SError = 1
severityToInt SWarn  = 2
severityToInt SInfo  = 3

-- | Look up type/hover information at a source position.
-- Queries the infoMap from CheckResult using interval lookup.
lookupInfoAtPos :: NormalizedUri -> SrcPos -> CheckResult -> Maybe Aeson.Value
lookupInfoAtPos nuri pos result =
  case IV.smallestContaining nuri pos result.infoMap of
    Nothing -> Nothing
    Just (srcRange, info) ->
      Just $ infoToHover nuri result.substitution srcRange info

-- | Convert type info to LSP hover format.
infoToHover :: NormalizedUri -> Substitution -> SrcRange -> Info -> Aeson.Value
infoToHover nuri subst srcRange info = Aeson.object
  [ "contents" .= Aeson.object
      [ "kind" .= ("markdown" :: Text)
      , "value" .= mdCodeBlock (infoToText nuri subst info)
      ]
  , "range" .= rangeToJson srcRange
  ]

-- | Convert Info to display text. A type is rendered with
-- 'prettyTypeForDisplay', as the VS Code hover and @#CHECK@ render it, so a
-- residual inference variable prints as @a@, not as the checker's @x4@.
infoToText :: NormalizedUri -> Substitution -> Info -> Text
infoToText nuri subst = \case
  TypeInfo ty _mTermKind ->
    prettyTypeForDisplay (applyFinalSubstitution subst nuri ty)
  KindInfo kind ->
    prettyLayout (typeFunction kind)
  TypeVariable ->
    "TYPE VARIABLE"

-- | Format as markdown code block.
mdCodeBlock :: Text -> Text
mdCodeBlock c = Text.unlines ["```", c, "```"]

-- | A kind of a type is its arity - convert to a Type for display.
-- (e.g., kind 0 = TYPE, kind 1 = FUNCTION FROM TYPE TO TYPE)
typeFunction :: Int -> L4.Syntax.Type' L4.Syntax.Resolved
typeFunction 0 = L4.Syntax.Type L4.Annotation.emptyAnno
typeFunction n | n > 0 =
  L4.Syntax.Fun L4.Annotation.emptyAnno
    (replicate n (L4.Syntax.MkOptionallyNamedType L4.Annotation.emptyAnno Nothing (L4.Syntax.Type L4.Annotation.emptyAnno)))
    (L4.Syntax.Type L4.Annotation.emptyAnno)
typeFunction _ = error "Internal error: negative arity of type constructor"

-- | Convert an evaluation result to JSON.
evalResultToJson :: ConstructorFieldNames -> EL.EvalDirectiveResult -> Aeson.Value
evalResultToJson fields edr = Aeson.object $
  [ "result" .= EL.datedOr (prettyEvalResult fields) edr.dated edr.result
  , "success" .= isSuccess edr.result
  , "severity" .= Diagnostic.severityToInt (evalResultSeverity edr.result)
  ] ++
  case edr.range of
    Nothing -> []
    Just r -> ["range" .= rangeToJson r]
  -- the run's notes (an early act, R-X6; an empty window) and the TYPICALLY
  -- defaults it took (W11), only when there are any, so a directive with none is
  -- unchanged; the same lines @l4 run --json@ carries under the same key
  ++ [ "notes" .= notes | let notes = edr.notes <> EL.defaultNotes edr.trace edr.presumed, not (null notes) ]
  -- what an undetermined result waits on, only for one
  ++ [ "undetermined" .= u | Just u <- [EL.undeterminedJson edr.result] ]
  where
    -- "success" is a NULLABLE boolean, and a refusal is the null. Saying
    -- @false@ would tell a consumer the assertion FAILED, which is a laundered
    -- answer: the program declined to answer, so there is no verdict to report.
    -- 'LSP.L4.Inspector' makes the same call ('Refused _ -> Nothing'), and the
    -- webview already types the field @boolean | null@ and renders null as
    -- neither success nor failure (ts-apps/webview/.../inspector-panel.svelte).
    -- The reason itself is in "result", via 'prettyAssertionOutcome'.
    --
    -- 'Errored' keeps its historical @false@: widening that is a separate
    -- decision about errors, not about refusals, and is not made here.
    isSuccess :: EL.EvalDirectiveValue -> Aeson.Value
    isSuccess (EL.Assertion EL.Holds) = Aeson.Bool True
    isSuccess (EL.Assertion EL.Fails) = Aeson.Bool False
    isSuccess (EL.Assertion (EL.FailsBecause _)) = Aeson.Bool False
    isSuccess (EL.Assertion (EL.Refused _)) = Aeson.Null
    isSuccess (EL.Assertion (EL.Errored _)) = Aeson.Bool False
    isSuccess (EL.Reduction (EL.Reduced _)) = Aeson.Bool True
    isSuccess (EL.Reduction (EL.ReducedRefused _)) = Aeson.Null
    isSuccess (EL.Reduction (EL.ReducedErrored _)) = Aeson.Bool False
    -- An undetermined result is null too: no verdict yet, and not an error;
    -- what it waits on is under "undetermined" (UNKNOWN-EVALUATION-SPEC
    -- §4.7.4).
    isSuccess (EL.Assertion (EL.Undetermined _)) = Aeson.Null
    isSuccess (EL.Reduction (EL.ReducedUndetermined _)) = Aeson.Null

-- | Pretty print an evaluation directive result value.
prettyEvalResult :: ConstructorFieldNames -> EL.EvalDirectiveValue -> Text
prettyEvalResult _fields (EL.Assertion a)                    = EL.prettyAssertionOutcome a
prettyEvalResult _fields (EL.Reduction (EL.ReducedErrored e)) = Text.unlines (prettyEvalException e)
prettyEvalResult _fields (EL.Reduction (EL.ReducedRefused r)) = Text.unlines (prettyRefusal r)
prettyEvalResult _fields (EL.Reduction o@(EL.ReducedUndetermined _)) = EL.prettyReductionOutcome o
prettyEvalResult fields  (EL.Reduction (EL.Reduced v))        = prettyLayoutNF fields v

-- | Generate ladder diagram visualization data for a specific DECIDE rule by name.
--
-- Same as 'l4Visualize' but targets a specific function by name.
-- Used for auto-refresh to update the currently selected function.
--
-- @
-- // Success:
-- {
--   "verDocId": { "uri": "...", "version": 0 },
--   "funDecl": { ... }
-- }
--
-- // Error (function not found or not visualizable):
-- {
--   "error": "...",
--   "notFound": true  // indicates function no longer exists
-- }
-- @
l4VisualizeByName :: Text -> Text -> Int -> Text -> Bool -> Text
l4VisualizeByName = l4VisualizeByNameOf . checkedSource

l4VisualizeByNameOf :: CheckedSource -> Text -> Int -> Text -> Bool -> Text
l4VisualizeByNameOf source uriText version functionName simplify =
  case source.check of
    Left (_, errors) ->
      encodeJson $ Aeson.object
        [ "error" .= Text.intercalate "; " errors
        ]
    Right result ->
      -- Only an SError-severity diagnostic is a type check error; a #CHECK
      -- info or a warning (exhaustiveness, the ASSUME deprecation) is not.
      if any ((== SError) . severity) result.tcdErrors
        then
          encodeJson $ Aeson.object
            [ "error" .= ("Type check error" :: Text)
            ]
        else
          -- Use the URI from type checking result to ensure substitution lookup works correctly
          case Ladder.visualizeByName result.tcdUri uriText version result.tcdModule result.tcdSubstitution simplify functionName of
            Left Ladder.InvalidProgramNoDecidesFound ->
              encodeJson $ Aeson.object
                [ "error" .= ("Function '" <> functionName <> "' not found or not visualizable" :: Text)
                , "notFound" .= True
                ]
            Left vizError ->
              encodeJson $ Aeson.object
                [ "error" .= Ladder.prettyPrintVizError vizError
                ]
            Right ladderInfo ->
              encodeJson ladderInfo

-- | Render the state graph of a regulative rule, addressed by name, as DOT.
--
-- The name is spelled the way 'l4CodeLenses' spells it in the lens's
-- arguments — 'L4.StateGraph.Lens.targetName' — so a click round-trips.
--
-- Returns:
--
-- @
-- { "name": "the tenancy", "dot": "digraph { ... }" }
-- // or
-- { "error": "...", "notFound": true }
-- @
--
-- Unlike 'l4VisualizeByName' this does not refuse on a type error elsewhere
-- in the module: the graph is extracted from the resolved syntax, and a rule
-- that resolved is drawable whatever its neighbours did.
l4StateGraphByName :: Text -> Text -> Text
l4StateGraphByName source functionName =
  case checkWithImports emptyVFS source of
    Left errors ->
      encodeJson $ Aeson.object
        [ "error" .= Text.intercalate "; " errors
        ]
    Right result ->
      case SGLens.stateGraphByName result.tcdModule functionName of
        Nothing ->
          encodeJson $ Aeson.object
            [ "error" .= ("Rule '" <> functionName <> "' not found or has no state graph" :: Text)
            , "notFound" .= True
            ]
        Just target ->
          SGLens.stateGraphResponseText target.targetGraph

-- | Get code lenses for all visualizable DECIDE rules — the ladder's
-- "Decision graph" above every boolean rule it can draw, and
-- "Show state graph" above every regulative rule 'L4.StateGraph' can
-- extract. The two sets are disjoint (R13 in LTS-VISUALISER.md §8), so no
-- line ever carries both.
--
-- Returns JSON array of code lens objects for Monaco:
--
-- @
-- [
--   {
--     "range": { "startLineNumber": 1, "startColumn": 1, "endLineNumber": 1, "endColumn": 1 },
--     "command": {
--       "id": "l4.visualize",
--       "title": "Decision graph",
--       "arguments": [{ "uri": "...", "version": 0 }, "functionName", false]
--     }
--   }
-- ]
-- @
l4CodeLenses :: Text -> Text -> Int -> Text
l4CodeLenses = l4CodeLensesOf . checkedSource

l4CodeLensesOf :: CheckedSource -> Text -> Int -> Text
l4CodeLensesOf source uriText version =
  case source.check of
    Left _errors ->
      -- Parse/import errors - return empty array (diagnostics shown separately)
      encodeJson ([] :: [Aeson.Value])
    Right result ->
      -- Generate lenses even when there are type check errors/warnings
      -- (the LSP does the same — CodeLens is always shown after successful parse)
      let decides = Ladder.findAllVisualizableDecides result.tcdUri result.tcdModule result.tcdSubstitution
          vizLenses = map (mkVizLens uriText version) decides
          stateGraphLenses = map (mkStateGraphLens uriText version) (SGLens.stateGraphTargets result.tcdModule)
          directiveLenses = collectDirectiveLenses (directiveToCodeLens uriText version) result.tcdModule
      in encodeJson (vizLenses <> stateGraphLenses <> directiveLenses)
  where
    mkVizLens :: Text -> Int -> Ladder.VisualizableDecide -> Aeson.Value
    mkVizLens uriTxt ver vd = Aeson.object
      [ "range" .= Aeson.object
          -- Monaco uses 1-indexed positions
          [ "startLineNumber" .= vd.vdStartLine
          , "startColumn" .= vd.vdStartCol
          , "endLineNumber" .= vd.vdStartLine
          , "endColumn" .= vd.vdStartCol
          ]
      , "command" .= Aeson.object
          [ "id" .= ("l4.visualize" :: Text)
          , "title" .= ("Decision graph" :: Text)
          , "arguments" .=
              [ Aeson.object [ "uri" .= uriTxt, "version" .= ver ]
              , Aeson.String vd.vdName
              , Aeson.Bool False
              ]
          ]
      ]

    -- Same shape as 'mkVizLens': name-addressed, Monaco 1-indexed. The
    -- arguments are [verDocId, name]; there is no simplify flag because
    -- there is nothing to simplify.
    mkStateGraphLens :: Text -> Int -> SGLens.StateGraphTarget -> Aeson.Value
    mkStateGraphLens uriTxt ver t = Aeson.object
      [ "range" .= Aeson.object
          [ "startLineNumber" .= t.targetStart.line
          , "startColumn" .= t.targetStart.column
          , "endLineNumber" .= t.targetStart.line
          , "endColumn" .= t.targetStart.column
          ]
      , "command" .= Aeson.object
          [ "id" .= ("l4.stateGraph" :: Text)
          , "title" .= ("Show state graph" :: Text)
          , "arguments" .=
              [ Aeson.object [ "uri" .= uriTxt, "version" .= ver ]
              , Aeson.String t.targetName
              ]
          ]
      ]

    directiveToCodeLens :: Text -> Int -> TopDecl Resolved -> [Aeson.Value]
    directiveToCodeLens uriTxt ver = \case
      Directive _ d ->
        case rangeOfNode d of
          Just rng ->
            let sp = rng.start
            in [ Aeson.object
                  [ "range" .= Aeson.object
                      [ "startLineNumber" .= sp.line
                      , "startColumn" .= sp.column
                      , "endLineNumber" .= sp.line
                      , "endColumn" .= sp.column
                      ]
                  , "command" .= Aeson.object
                      [ "id" .= ("l4.renderResult" :: Text)
                      , "title" .= ("Track result" :: Text)
                      , "arguments" .=
                          [ Aeson.object [ "uri" .= uriTxt, "version" .= ver ]
                          , Aeson.object [ "line" .= sp.line, "column" .= sp.column ]
                          , Aeson.String (directiveLabel d)
                          ]
                      ]
                  ]
               ]
          _ -> []
      _ -> []

    -- | Recursively collect directive lenses from all sections (including nested ones).
    -- foldTopDecls only traverses one level, but directives can be inside nested Sections.
    collectDirectiveLenses :: (TopDecl Resolved -> [Aeson.Value]) -> Module Resolved -> [Aeson.Value]
    collectDirectiveLenses f (MkModule _ _ section) = collectFromSection f section

    collectFromSection :: (TopDecl Resolved -> [Aeson.Value]) -> Section Resolved -> [Aeson.Value]
    collectFromSection f (MkSection _ _ _ _ topDecls) = concatMap (collectFromTopDecl f) topDecls

    collectFromTopDecl :: (TopDecl Resolved -> [Aeson.Value]) -> TopDecl Resolved -> [Aeson.Value]
    collectFromTopDecl f td = f td ++ case td of
      Section _ s -> collectFromSection f s
      _           -> []

-- | Go to definition at a position.
--
-- Returns JSON-encoded location or null:
--
-- @
-- // Found:
-- {
--   "range": {
--     "start": { "line": 0, "character": 0 },
--     "end": { "line": 0, "character": 10 }
--   }
-- }
--
-- // Not found:
-- null
-- @
l4Definition :: Text -> Int -> Int -> Text
l4Definition = l4DefinitionOf . checkedSource

l4DefinitionOf :: CheckedSource -> Int -> Int -> Text
l4DefinitionOf source line col =
  let pos = MkSrcPos line col
  in case source.check of
    Left _errors -> "null"
    Right result ->
      case findDefinition pos result.tcdModule of
        Nothing -> "null"
        Just range -> encodeJson $ srcRangeToLspRange range

-- | Find all references at a position.
--
-- Returns JSON-encoded array of locations:
--
-- @
-- [
--   {
--     "range": {
--       "start": { "line": 0, "character": 0 },
--       "end": { "line": 0, "character": 10 }
--     }
--   }
-- ]
-- @
l4References :: Text -> Int -> Int -> Text
l4References = l4ReferencesOf . checkedSource

l4ReferencesOf :: CheckedSource -> Int -> Int -> Text
l4ReferencesOf source line col =
  let pos = MkSrcPos line col
  in case source.check of
    Left _errors -> encodeJson ([] :: [Aeson.Value])
    Right result ->
      let ranges = findReferences pos result.tcdModule
          locs = map srcRangeToLspRange ranges
      in encodeJson locs

-- | Convert a SrcRange to LSP range format (0-indexed).
srcRangeToLspRange :: SrcRange -> Aeson.Value
srcRangeToLspRange (MkSrcRange (MkSrcPos startLine startCol) (MkSrcPos endLine endCol) _ _) =
  Aeson.object
    [ "range" .= Aeson.object
        [ "start" .= Aeson.object
            [ "line" .= (startLine - 1)  -- Convert to 0-indexed
            , "character" .= (startCol - 1)
            ]
        , "end" .= Aeson.object
            [ "line" .= (endLine - 1)
            , "character" .= (endCol - 1)
            ]
        ]
    ]

-- | Encode lexer tokens as LSP semantic tokens.
--
-- Token types (indices into legend):
-- 0=keyword, 1=type, 2=function, 3=variable, 4=number,
-- 5=string, 6=operator, 7=comment, 8=decorator
encodeSemanticTokens :: [PosToken] -> [Int]
encodeSemanticTokens tokens = go 0 0 tokens
  where
    go :: Int -> Int -> [PosToken] -> [Int]
    go _prevLine _prevCol [] = []
    go prevLine prevCol (tok : rest) =
      case tokenToSemanticType tok of
        Nothing -> go prevLine prevCol rest  -- Skip non-semantic tokens
        Just tokenType ->
          let currLine = tok.range.start.line - 1  -- Convert to 0-indexed
              currCol = tok.range.start.column - 1
              deltaLine = currLine - prevLine
              deltaCol = if deltaLine == 0 then currCol - prevCol else currCol
              len = tok.range.length
          in deltaLine : deltaCol : len : tokenType : 0  -- 0 = no modifiers
             : go currLine currCol rest

-- | Map a token to its semantic token type index.
-- Returns Nothing for tokens that shouldn't be highlighted.
tokenToSemanticType :: PosToken -> Maybe Int
tokenToSemanticType tok = case tok.payload of
  -- Keywords (type index 0)
  TKeywords _ -> Just 0
  
  -- Identifiers (type index 3 for variables)
  -- Note: We don't distinguish types from variables at the lexer level
  -- Type-based highlighting would require type checker results
  TIdentifiers (TIdentifier _) -> Just 3
  TIdentifiers (TQuoted _) -> Just 3
  TIdentifiers TGenitive -> Just 3
  
  -- Literals
  TLiterals (TIntLit _ _) -> Just 4      -- Numbers (type index 4)
  TLiterals (TRationalLit _ _) -> Just 4 -- Numbers (type index 4)
  TLiterals (TStringLit _ _) -> Just 5   -- Strings (type index 5)
  
  -- Operators (type index 6)
  TOperators _ -> Just 6
  
  -- Comments (type index 7)
  TSpaces (TLineComment _) -> Just 7
  TSpaces (TBlockComment _) -> Just 7
  TSpaces (TIgnoredAnnotation _ _) -> Just 7
  
  -- Annotations/decorators (type index 8)
  TAnnotations _ -> Just 8
  
  -- Skip whitespace, symbols, directives, etc.
  TSpaces _ -> Nothing
  TSymbols _ -> Nothing
  TDirectives _ -> Nothing
