{-# LANGUAGE ViewPatterns #-}
module Backend.Jl4 (createFunction, createRunFunctionFromCompiled, getFunctionDefinition, buildFunDecide, ModuleContext, CompiledModule(..), SharedModuleContext(..), precompileModule, buildSharedContext, buildCompiledFromShared, evaluateWithCompiled, typecheckModule, buildImportEnvironment, typecheckAndEvalBundle, emptyEvalEnvironment, requiresWrapperEvaluation, isOutOfScope, UndeclaredNames, undeclaredNamesOf, notInScopeAnswer, actionText, serializeBreachReason) where

import Base hiding (trace)
import qualified Base.DList as DList
import qualified Base.Map as Map
import qualified Base.Text as Text
import Control.Exception (evaluate)

import L4.Annotation
-- import qualified L4.Evaluate.Value as Eval
import qualified L4.Evaluate.ValueLazy as Eval
import qualified L4.EvaluateLazy as Eval
import L4.EvaluateLazy.Machine (EvalException (InternalEvalException), InternalEvalException (RuntimeScopeError), emptyEnvironment, jsonForMessage, parseDateText, parseTimeText, parseDatetimeText, jsonDateText, jsonTimeText, jsonDatetimeText)
import qualified L4.Evaluate.ValueLazy as EvalEnv (Environment)
import L4.EvaluateLazy.Trace
import L4.Refusal (PlanDecline, planDecline)
import L4.Viz.Lanes (MissingCases, missingCasesFrom, noMissingCases)
import qualified L4.EvaluateLazy.GraphViz2 as GraphViz
import L4.TracePolicy (apiDefaultPolicy, TracePolicy(..))
import qualified L4.TracePolicy as TracePolicy
import L4.Names
import L4.Print
import qualified L4.Print as Print
import L4.Syntax
import qualified L4.TypeCheck as TypeCheck
import L4.TypeCheck.Types (CheckError (OutOfScopeError), CheckErrorWithContext (..), EntityInfo, Environment)
import L4.Utils.Ratio
import Development.IDE.Graph (Action)
import qualified LSP.Core.Shake as Shake
import LSP.Core.Types.Diagnostics (FileDiagnostic (..), prettyDiagnostic)
import LSP.L4.Oneshot (oneshotL4ActionAndDiagnosticsIn, oneshotL4ActionAndErrorsIn)
import qualified LSP.L4.Rules as Rules
import Optics ((^.), (%))

import Language.LSP.Protocol.Types (Diagnostic (..), DiagnosticSeverity (..), normalizedFilePathToUri, toNormalizedFilePath)
import System.FilePath ((<.>), takeExtension, takeFileName)
import Data.Char (isSpace)
import qualified Data.Map.Strict as StrictMap
import qualified Data.Set as Set
import qualified L4.API.EmbeddedLibraries as EmbeddedLibraries

import Backend.Api
import Backend.CodeGen (generateEvalWrapper, GeneratedCode(..), AnswerShape(..), RequiredInput(..))
import Backend.MaybeLift (stringConversionFn)
import L4.Export (extractAssumeParamTypes, extractAssumeParamResolveds)
import L4.Export.ModuleInfo
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Aeson
import qualified Data.Scientific as Scientific
import qualified Data.Time as Time
import qualified Data.Vector as Vector

-- | Map from file path to file content for module resolution
type ModuleContext = Map FilePath Text

-- | Pre-compiled L4 module ready for fast evaluation.
-- Note: source text and module context are intentionally NOT stored here.
-- They are stored once per deployment (not per function) and passed
-- explicitly to evaluation functions that need them, to avoid retaining
-- N copies across N compiled functions from the same file.
data CompiledModule = CompiledModule
  { compiledModule :: !(Module Resolved)
  , compiledEnvironment :: !Environment              -- ^ Typechecker environment (for type info)
  , compiledEntityInfo :: !EntityInfo
  , compiledDecide :: !(Decide Resolved)
  , compiledImportEnv :: !EvalEnv.Environment        -- ^ Evaluator environment from imports
  , compiledAllDeclares :: ![Declare Resolved]       -- ^ DECLAREs from the entry file AND every transitively-imported file.
                                                     -- Consulted by 'buildModuleInfo' so a record parameter
                                                     -- whose type is defined in an IMPORT'd file resolves —
                                                     -- the entry module's own 'flattenDeclares' wouldn't see it.
  , compiledDecline :: !(Maybe PlanDecline)          -- ^ Why the function's rule may refuse ('L4.Refusal.planDecline'),
                                                     -- worked out once, when it is compiled, from the entry module and
                                                     -- every module it imports. Only this result is kept: keeping the
                                                     -- modules would keep every import's check result alive.
  , compiledMissingCases :: !MissingCases            -- ^ The cases the checker found missing from the module's
                                                     -- CONSIDERs, for the rule's decision graph.
  , compiledUndeclared :: !UndeclaredNames           -- ^ The entry file and the files it imports that read names they
                                                     -- never declare, which the deploy tolerates ('isOutOfScope'),
                                                     -- so that a call that reaches one is told so ('notInScopeAnswer').
  }
  deriving (Generic)

-- | The files of a deployment that read names they never declare, which the
-- deploy tolerates ('isOutOfScope'), by module.
type UndeclaredNames = Map NormalizedUri Undeclared

-- | What a file that reads names it never declares is told about them.
data Undeclared = Undeclared
  { undeclaredFile :: !Text
    -- ^ the file's path in the bundle
  , undeclaredNames :: ![Text]
    -- ^ the names it reads and never declares, as they are written
  , undeclaredMissing :: ![Text]
    -- ^ the modules its IMPORTs name that are neither a file of the bundle nor
    -- a module of the standard library, where such a name may have been meant
    -- to come from
  }

-- | Empty evaluator environment (for files with no imports)
emptyEvalEnvironment :: EvalEnv.Environment
emptyEvalEnvironment = emptyEnvironment

-- | Shared context for all functions compiled from the same source file.
-- Stored once per file and referenced by each CompiledModule to avoid
-- duplicating the AST, environments, and source text per function.
data SharedModuleContext = SharedModuleContext
  { sharedModule :: !(Module Resolved)
  , sharedEnvironment :: !Environment
  , sharedEntityInfo :: !EntityInfo
  , sharedModuleContext :: !ModuleContext
  , sharedImportEnv :: !EvalEnv.Environment
  , sharedSource :: !Text
  , sharedAllDeclares :: ![Declare Resolved]
    -- ^ DECLAREs from the entry file + every transitively-imported
    --   file. Carried through into 'CompiledModule.compiledAllDeclares'
    --   so direct-AST evaluation can resolve cross-file record types.
  , sharedDependencies :: ![Module Resolved]
    -- ^ Every module the entry file imports, directly or not. Read only
    --   while each function is compiled, for 'CompiledModule.compiledDecline';
    --   the shared context is not kept after compilation.
  , sharedMissingCases :: !MissingCases
    -- ^ The cases the checker found missing from the module's CONSIDERs.
  , sharedUndeclared :: !UndeclaredNames
    -- ^ The entry file and the files it imports that read names they never
    --   declare ('undeclaredNamesOf').
  }

-- | Build shared context from an already-typechecked module.
-- Call once per source file, then use 'buildCompiledFromShared' per function.
buildSharedContext
  :: FilePath
  -> Text
  -> ModuleContext
  -> Module Resolved
  -> [Module Resolved]
  -- ^ every module it imports, directly or not
  -> Environment
  -> EntityInfo
  -> IO SharedModuleContext
buildSharedContext filepath source moduleContext resolvedModule dependencies env entityInfo = do
  importEnv <- buildImportEnvironment filepath source moduleContext entityInfo
  pure SharedModuleContext
    { sharedModule = resolvedModule
    , sharedEnvironment = env
    , sharedEntityInfo = entityInfo
    , sharedModuleContext = moduleContext
    , sharedImportEnv = importEnv
    , sharedSource = source
    -- Fallback path (single-file compile, no bundle info): the best we
    -- can do is the entry module's own DECLAREs. The bundle-compile
    -- path in Compiler.hs overrides this with the full cross-file set
    -- via 'buildSharedContextWithDeclares'.
    , sharedAllDeclares = moduleDeclaresOnly resolvedModule
    , sharedDependencies = dependencies
    , sharedMissingCases = noMissingCases
    -- Nor does this path have the check's errors; the bundle-compile path
    -- in Compiler.hs gives them ('undeclaredNamesOf').
    , sharedUndeclared = Map.empty
    }

-- | Build a CompiledModule for a single function, reusing shared context.
-- Only extracts the function-specific Decide; everything else is shared.
buildCompiledFromShared :: SharedModuleContext -> RawName -> IO (Either Text CompiledModule)
buildCompiledFromShared shared funName = runExceptT $ do
  decide <- withExceptT evalErrorToText $ getFunctionDefinition funName shared.sharedModule
  decline <- liftIO $ evaluate $ force $ planDecline (shared.sharedModule : shared.sharedDependencies) decide
  pure CompiledModule
    { compiledModule = shared.sharedModule
    , compiledEnvironment = shared.sharedEnvironment
    , compiledEntityInfo = shared.sharedEntityInfo
    , compiledDecide = decide
    , compiledImportEnv = shared.sharedImportEnv
    , compiledAllDeclares = shared.sharedAllDeclares
    , compiledDecline = decline
    , compiledMissingCases = shared.sharedMissingCases
    , compiledUndeclared = shared.sharedUndeclared
    }
 where
  evalErrorToText :: EvaluatorError -> Text
  evalErrorToText (InterpreterError t) = t
  evalErrorToText (RequiredParameterMissing pm) = "Required parameter missing: expected " <> Text.textShow pm.expected <> ", got " <> Text.textShow pm.actual
  evalErrorToText (UnknownArguments args) = "Unknown arguments: " <> Text.intercalate ", " args
  evalErrorToText (CannotHandleParameterType lit) = "Cannot handle parameter type: " <> jsonForMessage (Aeson.toJSON lit)
  evalErrorToText CannotHandleUnknownVars = "Cannot handle unknown variables"
  evalErrorToText err@(EvaluatorRefused _) = prettyEvaluatorError err

-- | Where the 'IMPORT's of a deployed bundle may be resolved: the bundle's own
-- files (the VFS tier, consulted first), then the standard library built into
-- this binary, and nothing from the host. The service serves bundles that
-- somebody else uploaded, to callers who cannot see the machine it runs on, so
-- a `prelude.l4` in the working directory or a `JL4_LIBRARY_PATH` in the
-- environment must not be able to replace the stdlib for every deployment.
-- (Before this scope existed the service registered the stdlib at
-- `./<name>.l4`, which the VFS tier hits first, so the host could not replace
-- it either; registering it at `jl4-embedded:` made the host's files win,
-- silently — a deploy "applied" and every call answered 422 `sum is not in
-- scope` — and this scope is what makes that impossible.) Every session the
-- service opens uses this.
--
-- Ruled 2026-10-12: a deployment resolves its own files and the built-in
-- stdlib, nothing from the host. One of the conditions is that an IMPORT that
-- resolves to nothing is logged at WARN when a bundle is compiled, which a restart
-- does again ('typecheckAndEvalBundle' returns them); a refusal would need a
-- later ruling.
bundleScope :: Rules.LibraryScope
bundleScope = Rules.EmbeddedStdlibOnly

-- | Typecheck and evaluate all files in a bundle in a SINGLE Shake session.
-- This avoids creating N independent IDE sessions that redundantly re-parse
-- and re-typecheck overlapping imports. Shake caches intermediate results
-- (parse, import resolution, typecheck) and shares them across all files.
--
-- Returns per-file typecheck results and per-file evaluator environments
-- (for files that have exports and need import environments), and the IMPORTs
-- of the bundle's @.l4@ files that resolved to nothing, as (importing file,
-- module name). The caller says so in its log: the diagnostic for one is in the
-- session's store, which this function does not hand back, and a bundle with an
-- unresolvable IMPORT still compiles.
typecheckAndEvalBundle
  :: ModuleContext
  -- ^ All source files in the bundle (filepath -> content)
  -> [FilePath]
  -- ^ Files that need evaluator import environments (i.e., files with exports).
  -- Pass empty list to skip evaluation entirely (typecheck only).
  -> IO ( [(FilePath, Text)]
        -- ^ The errors the session reported, rendered, with the bundle file
        -- each belongs to. This is where the reason a file did not parse is
        -- to be found: its 'Rules.TypeCheckResult' is just 'Nothing'.
        , Map FilePath (Maybe Rules.TypeCheckResult)
        -- ^ Typecheck results per file (Nothing if typecheck failed)
        , Map FilePath EvalEnv.Environment
        -- ^ Evaluator import environments for requested files
        , [(FilePath, Text)]
        -- ^ IMPORTs that resolved to nothing: (importing file, module name)
        )
typecheckAndEvalBundle moduleContext evalFiles = do
  fixedNow <- Eval.readFixedNowEnv
  evalConfig <- Eval.resolveEvalConfig fixedNow apiDefaultPolicy

  -- Core libraries (prelude, …) to register as virtual files, unless the
  -- deployment ships a file of the same basename. They are registered at
  -- `Shake.embeddedLibraryUri`, the one URI the resolver hands back for an
  -- embedded winner, so every importer that falls through to the embedded tier
  -- names the same module: a bundle must not hold two `prelude` modules (the
  -- duplicate-module ambiguity, e.g. "ambiguous __GEQ__" on `count xs >= n`).
  -- This service used to register them at `./<name>.l4`; see
  -- `Shake.embeddedLibraryUriScheme` for why that key is forgeable.
  --
  -- This registration does NOT make `IMPORT prelude` resolve to the stdlib.
  -- The VFS tier probes `project:/` and `./<module>.l4` keys, which a
  -- `jl4-embedded:/` URI can never match, so what makes the stdlib the answer
  -- is the resolver's embedded tier, and what keeps anything else from
  -- standing in for it is that every session below runs under
  -- `Rules.EmbeddedStdlibOnly` ('bundleScope'). Since 'Shake.getVirtualFile'
  -- serves the same libraries from a pure map, these writes are redundant for
  -- lookup; they stay *dependencies* (NOT added to `allUris`), so they are
  -- never serialized or surfaced as deployment files — only resolved when
  -- imported.
  let bundleBasenames = Set.fromList (map takeFileName (StrictMap.keys moduleContext))
      embeddedLibFiles =
        [ (name, content)
        | (name, content) <- StrictMap.toList EmbeddedLibraries.embeddedLibraries
        , not ((Text.unpack name <.> "l4") `Set.member` bundleBasenames)
        ]

  -- Use the first file's directory as the session root (arbitrary but required)
  let allFiles = StrictMap.toList moduleContext
  case allFiles of
    [] -> pure ([], StrictMap.empty, StrictMap.empty, [])
    ((firstPath, _) : _) -> do
      (_log, diags, (tcMap, evalMap, unresolved)) <- oneshotL4ActionAndDiagnosticsIn bundleScope evalConfig firstPath $ \_nfp -> do
        -- Register ALL bundle files as virtual files in one go.
        -- Use the full path from the bundle (not just the basename) to avoid
        -- collisions when multiple files share the same filename in different dirs.
        fileNfps <- forM allFiles $ \(path, content) -> do
          let nfp = toNormalizedFilePath ("./" <> path)
          _ <- Shake.addVirtualFile nfp content
          pure (path, nfp, normalizedFilePathToUri nfp)

        -- Register embedded core libraries as stable virtual files (dependencies
        -- only — deliberately NOT added to allUris, see note above).
        forM_ embeddedLibFiles $ \(libName, content) ->
          void $ Shake.addVirtualFileUri (Shake.embeddedLibraryUri libName) content

        -- Typecheck ALL bundle files in one batch — Shake shares import resolution
        let allUris = [uri | (_, _, uri) <- fileNfps]
        tcResults <- Shake.uses Rules.TypeCheck allUris

        let tcMap = StrictMap.fromList
              [(path, mTc) | ((path, _, _), mTc) <- zip fileNfps (toList tcResults)]

        -- The IMPORTs that found nothing. The typecheck above has already
        -- resolved every import, so this reads memoised results.
        unresolved <- fmap concat $
          forM [(path, uri) | (path, _, uri) <- fileNfps, takeExtension path == ".l4"] $
            \(path, uri) -> map (path,) <$> Rules.unresolvedImports uri

        -- Build evaluator import environments for files that need them.
        -- Uses GetLazyEvaluationDependencies which recursively evaluates imports.
        -- Within the same session, Shake reuses already-evaluated imports: the
        -- rule ignores the call stack in its key and evaluates each file once
        -- (GetLazyEvaluationDependenciesFile, smucclaw/l4-ide#1008). Before
        -- that, the stack made each file's imports separate keys, and nothing
        -- was shared between bundle files. A file whose only errors are names
        -- it reads and never declares is evaluated on top of its imports all
        -- the same ('evaluateDeployedFile').
        let evalUriMap = [(path, uri) | (path, _, uri) <- fileNfps
                                      , path `elem` evalFiles]
        evalPairs <- forM evalUriMap $ \(path, uri) -> do
          mResult <- evaluateDeployedFile evalConfig uri
          pure (path, mResult)

        let evalMap = StrictMap.fromList
              [ (path, env)
              | (path, Just (env, _dirResults)) <- evalPairs
              ]

        pure (tcMap, evalMap, unresolved)

      -- The errors of the bundle's own files; a library's are its own business.
      let uriToPath = StrictMap.fromList
            [ (normalizedFilePathToUri (toNormalizedFilePath ("./" <> path)), path)
            | (path, _) <- allFiles
            ]
          errs =
            [ (path, Text.pack (show (prettyDiagnostic d)))
            | d@FileDiagnostic{fdFilePath = uri, fdLspDiagnostic = Diagnostic{_severity = Just DiagnosticSeverity_Error}} <- diags
            , Just path <- [StrictMap.lookup uri uriToPath]
            ]
      pure (errs, tcMap, evalMap, unresolved)

buildFunDecide :: Text -> FunctionDeclaration -> ExceptT EvaluatorError IO (Decide Resolved)
buildFunDecide fnImpl fnDecl = do
  (initErrs, mTcRes) <- typecheckModule file fnImpl Map.empty

  tcRes <- case mTcRes of
    Nothing -> throwError $ InterpreterError (mconcat initErrs)
    Just tcRes -> pure tcRes

  getFunctionDefinition funRawName tcRes.module'
 where
  file = Text.unpack fnDecl.name <.> "l4"
  funRawName = mkNormalName fnDecl.name

-- | Precompile an L4 module for fast repeated evaluation
precompileModule
  :: FilePath
  -> Text
  -> ModuleContext
  -> RawName
  -> IO (Either Text CompiledModule)
precompileModule filepath source moduleContext funName = runExceptT $ do
  -- Parse and typecheck once
  (errs, mTcRes) <- liftIO $ typecheckModule filepath source moduleContext
  tcRes <- case mTcRes of
    Nothing -> throwError $ mconcat errs
    Just tcRes -> pure tcRes

  -- Extract the function definition
  decide <- withExceptT evalErrorToText $ getFunctionDefinition funName tcRes.module'

  -- Pre-evaluate import dependencies to get the evaluator Environment
  -- This is needed because execEvalExprInContextOfModule expects the import
  -- environment to be pre-computed (it only evaluates the current module fresh)
  importEnv <- liftIO $ buildImportEnvironment filepath source moduleContext tcRes.entityInfo

  -- Whether the rule may refuse, worked out now so the imports are not kept.
  decline <- liftIO $ evaluate $ force $
    planDecline (tcRes.module' : map (.module') (Rules.transitiveDependencies tcRes)) decide

  -- Build the compiled module. precompileModule is the single-file
  -- fallback — bundle compilation populates `compiledAllDeclares` from
  -- the full import graph in Compiler.hs. Here we only have the entry
  -- module's AST, so we fall back to its own declarations; that's the
  -- best we can do without re-running the whole bundle typecheck.
  pure CompiledModule
    { compiledModule = tcRes.module'
    , compiledEnvironment = tcRes.environment
    , compiledEntityInfo = tcRes.entityInfo
    , compiledDecide = decide
    , compiledImportEnv = importEnv
    , compiledAllDeclares = moduleDeclaresOnly tcRes.module'
    , compiledDecline = decline
    , compiledMissingCases = missingCasesFrom (tcRes.infos <> tcRes.errors)
    -- Nor does it know which of the file's IMPORTs resolve to nothing: only
    -- the bundle's session tells ('typecheckAndEvalBundle').
    , compiledUndeclared = undeclaredNamesOf moduleContext [] tcRes
    }
 where
  evalErrorToText :: EvaluatorError -> Text
  evalErrorToText (InterpreterError t) = t
  evalErrorToText (RequiredParameterMissing pm) = "Required parameter missing: expected " <> Text.textShow pm.expected <> ", got " <> Text.textShow pm.actual
  evalErrorToText (UnknownArguments args) = "Unknown arguments: " <> Text.intercalate ", " args
  evalErrorToText (CannotHandleParameterType lit) = "Cannot handle parameter type: " <> jsonForMessage (Aeson.toJSON lit)
  evalErrorToText CannotHandleUnknownVars = "Cannot handle unknown variables"
  evalErrorToText err@(EvaluatorRefused _) = prettyEvaluatorError err

-- ----------------------------------------------------------------------------
-- Direct AST evaluation (avoiding text round-trip)
-- ----------------------------------------------------------------------------

-- | Integer literal shortcut.
numLit :: Int -> Expr Resolved
numLit n = Lit emptyAnno (NumericLit emptyAnno (fromIntegral n))

-- | Is this 'Type' Resolved' a nullary application of the given
-- built-in 'Unique'? Works for DATE / TIME / DATETIME / NUMBER / etc.
isTypeUnique :: Unique -> Type' Resolved -> Bool
isTypeUnique u (TyApp _ name _) = getUnique name == u
isTypeUnique _ _                = False

-- | The types of a function's inputs, with a synonym for a MAYBE at the head of
-- a type replaced by the MAYBE it stands for. Any other type is left as written.
--
-- The generated wrapper decides from the head of an input's type whether the
-- input may be left out or sent as @null@ ('Backend.CodeGen.isMaybeType'), and
-- it does not expand a synonym. So an input declared through a synonym for a
-- MAYBE was a required one: a @null@ for it, in a batch case or an MCP call, or
-- a @{}@ value anywhere, was refused as a missing parameter. Expanding the head
-- fixes that.
--
-- Every other kind of synonym is left as written: the JSON decoder expands a
-- synonym itself ('L4.EvaluateLazy.Machine.expandTypeSynonyms'), so the wrapper
-- answers an input declared through one. Only the head of the type is looked at.
maybeSynonymHeads :: [Declare Resolved] -> [(Text, Type' Resolved)] -> [(Text, Type' Resolved)]
maybeSynonymHeads decls tys = [ (name, headOf ty) | (name, ty) <- tys ]
  where
    mi = buildModuleInfo decls
    headOf ty = case expandSyn mi ty of
      expanded | isJust (stripMaybe expanded) -> expanded
      _                                        -> ty

-- | Convert an 'FnLiteral' (possibly missing) to an L4 AST expression
-- that matches the expected 'Type' Resolved'. Handles MAYBE wrapping /
-- unwrapping, record construction (via declaration-order field lookup),
-- enum constructor coercion from 'FnLitString', and nested lists /
-- records. Returns 'Left' for cases that can't be represented as a pure
-- AST value ('FnUnknown' / 'FnUncertain' against a non-MAYBE type) —
-- callers can then fall back to the wrapper path.
fnLiteralToExprTyped
  :: ModuleInfo
  -> Type' Resolved
  -> Maybe FnLiteral
  -> Either Text (Expr Resolved)
fnLiteralToExprTyped mi ty0 mVal
  -- MAYBE type: map missing / null / explicit NOTHING literal to NOTHING,
  -- anything else to JUST <recurse with inner type>.
  | Just inner <- stripMaybe ty =
      case mVal of
        Nothing                  -> Right (App emptyAnno TypeCheck.nothingRef [])
        Just FnUnknown           -> Right (App emptyAnno TypeCheck.nothingRef [])
        Just (FnLitString "NOTHING") ->
          Right (App emptyAnno TypeCheck.nothingRef [])
        Just v -> do
          e <- fnLiteralToExprTyped mi inner (Just v)
          Right (App emptyAnno TypeCheck.justRef [e])
  | otherwise = case mVal of
      Nothing          -> Left "missing required parameter"
      Just FnUnknown   -> Left "unknown value for a non-MAYBE parameter"
      Just FnUncertain -> Left "uncertain value is not supported in direct evaluation"
      Just v           -> nonMaybeValue mi ty v
  where
    ty = expandSyn mi ty0

nonMaybeValue
  :: ModuleInfo
  -> Type' Resolved
  -> FnLiteral
  -> Either Text (Expr Resolved)
nonMaybeValue mi ty
  -- An EITHER is read only as the schema publishes it, {"LEFT": [v]} or
  -- {"RIGHT": [v]} (the wire-form bench, card J3, option B). A bare value, or
  -- an object with both keys or neither, is refused: read without its side,
  -- it reached the rule as a value its type does not allow (review of #779,
  -- 2026-11-17).
  | Just (leftTy, rightTy) <- stripEither ty = \case
      FnObject [("LEFT", FnArray [v])] -> side TypeCheck.leftRef leftTy v
      FnObject [("RIGHT", FnArray [v])] -> side TypeCheck.rightRef rightTy v
      FnUnknown -> Left "unknown value for a non-MAYBE parameter"
      FnUncertain -> Left "uncertain value is not supported in direct evaluation"
      _ -> Left eitherFormMessage
  | otherwise = nonEitherValue mi ty
  where
    side ref sideTy v = do
      e <- fnLiteralToExprTyped mi sideTy (Just v)
      Right (App emptyAnno ref [e])

-- | What a request is told when it sends an EITHER in any other form.
eitherFormMessage :: Text
eitherFormMessage = "an EITHER is written {\"LEFT\": [value]} or {\"RIGHT\": [value]}"

-- | The first place in an input's value where an EITHER is not written
-- @{"LEFT": [v]}@ or @{"RIGHT": [v]}@ ('eitherFormMessage'), or a value of a type
-- with a constructor that carries fields is neither a constructor's name nor
-- @{"Card": {its fields}}@, or is the bare name of one that carries fields
-- ('taggedFormMessage', 'bareConstructorMessage'), or a value of a record type
-- is not an object ('recordFormMessage'). It walks the value along its
-- type, through MAYBE, LIST, records, constructors' fields and synonyms, and passes
-- over a missing, unknown or uncertain value, which the paths answer for
-- themselves. Run before a request is routed, so the wrapper path, which reads
-- its inputs with JSONDECODE, refuses with the input's name as the direct
-- path does.
wireFormError :: ModuleInfo -> Type' Resolved -> FnLiteral -> Maybe Text
wireFormError mi ty0 val = case val of
  FnUnknown -> Nothing
  FnUncertain -> Nothing
  _ | Just inner <- stripMaybe ty -> case val of
        FnLitString "NOTHING" -> Nothing
        _ -> wireFormError mi inner val
    | Just (leftTy, rightTy) <- stripEither ty -> case val of
        FnObject [("LEFT", FnArray [v])] -> wireFormError mi leftTy v
        FnObject [("RIGHT", FnArray [v])] -> wireFormError mi rightTy v
        _ -> Just eitherFormMessage
    | Just elemTy <- stripList ty -> case val of
        FnArray xs -> listToMaybe (mapMaybe (wireFormError mi elemTy) xs)
        _ -> Just "a LIST is an array"
    -- A record is an object of its fields. Anything else used to reach the rule
    -- as a value its type does not allow on the direct path, where JSONDECODE,
    -- on the wrapper path, refused it.
    | Just (_, decl) <- lookupRecord mi ty -> case val of
        FnObject fields ->
          listToMaybe
            [ e | (fname, fty) <- decl, Just v <- [lookup fname fields], Just e <- [wireFormError mi fty v] ]
        _ -> Just (recordFormMessage ty decl)
    -- A constructor that carries fields is written {"Card": {its fields}}, and
    -- one that carries none its name (card J1, option A; HATBOX).
    | Just tagged@(_, ctors) <- lookupTagged mi ty -> case val of
        FnLitString s -> case findCtor s ctors of
          Just (_, _, []) -> Nothing
          Just (_, _, _ : _) -> Just (bareConstructorMessage s)
          -- a name the type does not have: JSONDECODE refuses it, and the
          -- direct path did, as an "unknown enum variant", both without the
          -- form the type is written in
          Nothing -> Just (taggedFormMessage tagged)
        FnObject [(k, inner)]
          | Just (_, _, decl@(_ : _)) <- findCtor k ctors
          , Just fields <- constructorFieldsOf inner ->
              listToMaybe
                [ e | (fname, fty) <- decl, Just v <- [lookup fname fields], Just e <- [wireFormError mi fty v] ]
        _ -> Just (taggedFormMessage tagged)
    -- An enumeration, a type none of whose constructors carries fields, is
    -- the name of one of them. A name it does not have was refused on the
    -- direct path alone, as an "unknown enum variant", and a number or a
    -- boolean reached the rule as it stood on both paths, so a CONSIDER on it
    -- found no branch, and one that ends in OTHERWISE answered it (review of
    -- #779, 2026-11-21). A record-like type is among the records, above, and a
    -- type with a constructor that carries fields among the tagged ones.
    | Just variants <- lookupEnum mi ty -> case val of
        FnLitString s | isJust (lookup s variants) -> Nothing
        _ -> Just (enumFormMessage ty variants)
    | otherwise -> scalarFormError ty val
  where
    ty = expandSyn mi ty0

-- | A value of a basic type in a form JSONDECODE refuses, which the wrapper
-- path reads its inputs with: a BOOLEAN is true or false, a NUMBER a number,
-- a STRING a string, and a DATE, a TIME or a DATETIME a string that
-- JSONDECODE's own reader reads ('jsonDateText', 'jsonTimeText',
-- 'jsonDatetimeText'). The direct path passed anything else to the rule as
-- it stood, so "TRUE" for a BOOLEAN stopped on an internal type error, 5 for
-- a STRING was answered 5, and a number for a DATE was answered as that
-- number (assumed, not ruled; review of #779, 2026-11-21). Anything
-- JSONDECODE reads is let through, so the two paths read the same values.
scalarFormError :: Type' Resolved -> FnLiteral -> Maybe Text
scalarFormError ty val
  | isTypeUnique TypeCheck.booleanUnique ty = case val of
      FnLitBool _ -> Nothing
      _ -> Just "a BOOLEAN is true or false"
  | isTypeUnique TypeCheck.numberUnique ty = case val of
      FnLitInt _ -> Nothing
      FnLitDouble _ -> Nothing
      _ -> Just "a NUMBER is a number, such as 5 or 2.5"
  | isTypeUnique TypeCheck.stringUnique ty = case val of
      FnLitString _ -> Nothing
      _ -> Just "a STRING is a string, in quotes"
  | isTypeUnique TypeCheck.dateUnique ty =
      temporal "DATE" "\"2026-01-31\"" (isJust . jsonDateText)
  | isTypeUnique TypeCheck.timeUnique ty =
      temporal "TIME" "\"14:30:00\" or \"14:30\"" (isJust . jsonTimeText)
  | isTypeUnique TypeCheck.datetimeUnique ty =
      temporal "DATETIME" "\"2026-01-31T14:30:00Z\"" (isJust . jsonDatetimeText)
  | otherwise = Nothing
  where
    -- a string that does not parse is quoted, in the words the wrapper used
    -- when TODATE could not read one ('wrapperDeclined')
    temporal name example parses = case val of
      FnLitString s
        | parses s -> Nothing
        | otherwise -> Just ("could not read " <> Text.textShow s <> " as a " <> name <> ", a string such as " <> example)
      _ -> Just ("a " <> name <> " is a string such as " <> example)

-- | What a request is told when it sends a value of an enumeration that is not
-- the name of one of its constructors. The words are those of JSONDECODE's
-- error for it ('L4.EvaluateLazy.Machine.jsonValueToEnumeration').
enumFormMessage :: Type' Resolved -> [(Text, Resolved)] -> Text
enumFormMessage ty variants =
  "a `" <> tyName <> "` is " <> theNames
  where
    tyName = case ty of
      TyApp _ name _ -> rawNameToText (rawName (getActual name))
      _ -> "enumeration"
    quoted = [ "\"" <> n <> "\"" | (n, _) <- variants ]
    theNames = case quoted of
      [one] -> "the string " <> one <> ", the name of its constructor"
      _ -> "one of the strings " <> Text.intercalate ", " quoted <> ", the names of its constructors"

-- | What a request is told when it sends a value of a record type that is not
-- an object.
recordFormMessage :: Type' Resolved -> [(Text, Type' Resolved)] -> Text
recordFormMessage ty decl =
  "a `" <> tyName <> "` is an object of its fields (" <> Text.intercalate ", " (map fst decl) <> ")"
  where
    tyName = case ty of
      TyApp _ name _ -> rawNameToText (rawName (getActual name))
      _ -> "record"

-- | The fields given to a tagged constructor: an object's, or none for @{}@
-- (which the request reads as 'FnUncertain') or @null@ (which the wrapper path
-- writes for it).
constructorFieldsOf :: FnLiteral -> Maybe [(Text, FnLiteral)]
constructorFieldsOf = \case
  FnObject fields -> Just fields
  FnUncertain -> Just []
  FnUnknown -> Just []
  _ -> Nothing

-- | A constructor of a tagged type, by name.
findCtor :: Text -> [(Text, Resolved, [(Text, Type' Resolved)])] -> Maybe (Text, Resolved, [(Text, Type' Resolved)])
findCtor s ctors = listToMaybe [ c | c@(n, _, _) <- ctors, n == s ]

-- | What a request is told when it sends a constructor that carries fields as
-- its bare name.
bareConstructorMessage :: Text -> Text
bareConstructorMessage s = "the constructor `" <> s <> "` carries fields, so it is written {\"" <> s <> "\": {its fields}}"

-- | What a request is told when it sends a value of a tagged type in a form
-- that is neither a constructor's name nor {"Card": {its fields}}.
taggedFormMessage :: (Text, [(Text, Resolved, [(Text, Type' Resolved)])]) -> Text
taggedFormMessage (tyName, ctors) =
  "a `" <> tyName <> "` is the name of a constructor that carries no fields ("
    <> Text.intercalate ", " [ n | (n, _, []) <- ctors ]
    <> ") or {\"<constructor>\": {its fields}} for one that does ("
    <> Text.intercalate ", " [ n | (n, _, _ : _) <- ctors ]
    <> ")"

nonEitherValue
  :: ModuleInfo
  -> Type' Resolved
  -> FnLiteral
  -> Either Text (Expr Resolved)
nonEitherValue mi ty = \case
  FnLitInt i     -> Right (Lit emptyAnno (NumericLit emptyAnno (fromIntegral i)))
  FnLitDouble d  -> Right (Lit emptyAnno (NumericLit emptyAnno
                            (toRational (Scientific.fromFloatDigits d))))
  FnLitBool True  -> Right (App emptyAnno TypeCheck.trueRef [])
  FnLitBool False -> Right (App emptyAnno TypeCheck.falseRef [])
  FnLitString s
    -- A constructor that carries fields is not its bare name (card J1, option A).
    | Just (_, ctors) <- lookupTagged mi ty, Just (_, _, _ : _) <- findCtor s ctors ->
        Left (bareConstructorMessage s)
    -- If the expected type is an enum, resolve the string to a variant.
    | Just variants <- lookupEnum mi ty ->
        case lookup s variants of
          Just ref -> Right (App emptyAnno ref [])
          Nothing  -> Left ("unknown enum variant: " <> s)
    -- Date / time / datetime strings against a temporal parameter.
    -- The wire format mirrors JSON Schema ('date', 'time', 'date-time'
    -- formats); parse here and emit the primitive constructor so the
    -- evaluator sees a real temporal value instead of a rejected
    -- STRING literal.
    --
    -- A DATE, a TIME and a DATETIME are read by JSONDECODE's readers, which
    -- the check before routing reads them with ('scalarFormError'), so the
    -- direct path reads the same values as the wrapper: "31/01/2026" was a
    -- STRING here and a DATE there, and "10:30:15.5" lost its half second
    -- (assumed, not ruled; review of #779, 2026-11-21). Those readers read
    -- the forms this path read with parsers of its own, which are gone.
    | isTypeUnique TypeCheck.dateUnique ty, Just day <- jsonDateText s ->
        let (y, m, d) = Time.toGregorian day
        in Right (App emptyAnno TypeCheck.dateFromDMYRef
                    [numLit d, numLit m, Lit emptyAnno (NumericLit emptyAnno (fromInteger y))])
    | isTypeUnique TypeCheck.timeUnique ty, Just tod <- jsonTimeText s ->
        Right (App emptyAnno TypeCheck.timeFromHMSRef
                 [ numLit (Time.todHour tod), numLit (Time.todMin tod)
                 , Lit emptyAnno (NumericLit emptyAnno (toRational (Time.todSec tod))) ])
    -- A DATETIME is the instant JSONDECODE reads: in the zone the string names
    -- by name, as written there, and otherwise in UTC. An offset ("+08:00")
    -- used to stop as an unknown timezone, and a fraction of a second was
    -- dropped.
    | isTypeUnique TypeCheck.datetimeUnique ty, Just (utc, named) <- jsonDatetimeText s ->
        let (zone, written) = case named of
              Just (z, lt) -> (z, lt)
              Nothing -> ("UTC", Time.utcToLocalTime Time.utc utc)
            (y, m, d) = Time.toGregorian (Time.localDay written)
            tod = Time.localTimeOfDay written
        in Right (App emptyAnno TypeCheck.datetimeFromDTZRef
                    [ App emptyAnno TypeCheck.dateFromDMYRef
                        [numLit d, numLit m, Lit emptyAnno (NumericLit emptyAnno (fromInteger y))]
                    , App emptyAnno TypeCheck.timeFromHMSRef
                        [ numLit (Time.todHour tod), numLit (Time.todMin tod)
                        , Lit emptyAnno (NumericLit emptyAnno (toRational (Time.todSec tod))) ]
                    , Lit emptyAnno (StringLit emptyAnno zone)
                    ])
    -- Otherwise treat as a plain STRING literal.
    | otherwise -> Right (Lit emptyAnno (StringLit emptyAnno s))
  FnArray xs ->
    case stripList ty of
      Just elemTy -> List emptyAnno <$> traverse (\v -> fnLiteralToExprTyped mi elemTy (Just v)) xs
      Nothing     -> Left "FnArray but expected type is not LIST"
  FnObject fields
    -- {"Card": {its fields}}: the constructor, given its fields in declaration
    -- order, read as a record's are (card J1, option A; HATBOX).
    | Just tagged@(_, ctors) <- lookupTagged mi ty ->
        case fields of
          [(k, given)]
            | Just (_, ref, decl@(_ : _)) <- findCtor k ctors
            , Just inner <- constructorFieldsOf given -> do
                let innerMap = Map.fromList inner
                argExprs <- forM decl $ \(fname, fty) ->
                  fnLiteralToExprTyped mi fty (Map.lookup fname innerMap)
                Right (App emptyAnno ref argExprs)
          _ -> Left (taggedFormMessage tagged)
    | Just (ctorRef, decl) <- lookupRecord mi ty -> do
        -- Walk the record's fields in declaration order and pick each
        -- value from the supplied FnObject (missing fields are handled
        -- by the MAYBE branch above via 'Nothing').
        let fieldMap = Map.fromList fields
        argExprs <- forM decl $ \(fname, fty) ->
          fnLiteralToExprTyped mi fty (Map.lookup fname fieldMap)
        Right (App emptyAnno ctorRef argExprs)
    | otherwise ->
        Left "FnObject but expected type is not a known record"
  FnUnknown   -> Left "unknown value for a non-MAYBE parameter"
  FnUncertain -> Left "uncertain value is not supported in direct evaluation"

-- | Get the function's Resolved name from the compiled decide
getFunctionResolved :: Decide Resolved -> Resolved
getFunctionResolved (MkDecide _ _ (MkAppForm _ funName _ _) _) = funName

-- | Build the function call expression from function name and argument expressions
-- Arguments must be in the correct order (matching the function signature)
buildFunctionCallExpr :: Resolved -> [Expr Resolved] -> Expr Resolved
buildFunctionCallExpr funName args =
  App emptyAnno funName args

-- | Check if any parameter value requires wrapper-based evaluation
-- Returns True for:
-- - Missing parameters (Nothing) - need wrapper to handle as UNKNOWN
-- - FnObject, FnUncertain, FnUnknown, FnLitString (enum coercion)
-- These types need JSONDECODE to handle properly
-- | The only shapes direct-AST can't express are 'FnUncertain' (an
-- L4 UNCERTAIN value) and 'FnUnknown' outside a MAYBE-typed slot. The
-- direct path handles everything else — including records, enums,
-- lists, and missing optional parameters — in 'fnLiteralToExprTyped'.
requiresWrapperEvaluation :: [(Text, Maybe FnLiteral)] -> Bool
requiresWrapperEvaluation = any (\(_, mVal) -> maybe False needsWrapper mVal)
  where
    needsWrapper :: FnLiteral -> Bool
    needsWrapper FnUncertain    = True
    needsWrapper FnUnknown      = True
    needsWrapper (FnArray xs)   = any needsWrapper xs
    needsWrapper (FnObject kvs) = any (needsWrapper . snd) kvs
    needsWrapper _              = False

-- | Evaluate using precompiled module (fast path) - direct AST evaluation
-- This avoids the text round-trip through prettyLayout and re-parsing
-- Falls back to wrapper-based evaluation for FnObject parameters or missing params
evaluateWithCompiled
  :: FilePath
  -> FunctionDeclaration
  -> CompiledModule
  -> Text  -- ^ Original source text (for wrapper fallback)
  -> ModuleContext  -- ^ Module context (for wrapper fallback IMPORT resolution)
  -> [(Text, Maybe FnLiteral)]
  -> TraceLevel
  -> Bool
  -> ExceptT EvaluatorError IO ResponseWithReason
evaluateWithCompiled filepath fnDecl compiled sourceText modContext params traceLevel includeGraphViz = do
  -- Fill in missing parameters with Nothing
  -- The input params may only contain provided parameters; we need explicit Nothing
  -- entries for missing parameters so requiresWrapperEvaluation can detect them
  let expectedParams = map fst (extractParamTypes compiled.compiledDecide)
      inputMap = Map.fromList params
      -- join flattens Maybe (Maybe FnLiteral) -> Maybe FnLiteral
      fullParams = [(name, join $ Map.lookup name inputMap) | name <- expectedParams]
      -- ASSUMEs referenced by the function body — promoted to parameters in
      -- the schema and bound locally via LetIn in the direct-AST path.
      assumeRefs = extractAssumeParamResolveds compiled.compiledModule compiled.compiledDecide
      assumeNameOf r = rawNameToText (rawName (getActual r))
      assumeValues = [(assumeNameOf r, join $ Map.lookup (assumeNameOf r) inputMap) | (r, _) <- assumeRefs]

  checkWireForms compiled params

  -- Fall back to the wrapper path only for values the direct path can't express
  -- as AST (FnObject / FnUncertain / FnUnknown / missing non-MAYBE). ASSUMEs
  -- are handled directly via LetIn bindings.
  if requiresWrapperEvaluation (fullParams ++ assumeValues)
    then evaluateWithWrapper filepath fnDecl compiled sourceText modContext params traceLevel includeGraphViz
    else evaluateDirectAST compiled fullParams assumeRefs assumeValues traceLevel includeGraphViz

-- | Refuse a request that sends an EITHER in any form but @{"LEFT": [v]}@ or
-- @{"RIGHT": [v]}@, or a constructor in any form but its name or
-- @{"Card": {its fields}}@ ('wireFormError'), anywhere in an input, naming the input as the direct path
-- does ('evaluateDirectAST'). It runs before a request is routed, so the
-- wrapper path, a batch case, an MCP tool call and a contract rule refuse it
-- alike; without it the wrapper's JSONDECODE refuses it too, but without the
-- input's name.
checkWireForms :: CompiledModule -> [(Text, Maybe FnLiteral)] -> ExceptT EvaluatorError IO ()
checkWireForms compiled params =
  case listToMaybe (mapMaybe bad (givens <> assumes)) of
    Just err -> throwError (InterpreterError err)
    Nothing -> pure ()
  where
    mi = buildModuleInfo compiled.compiledAllDeclares
    inputMap = Map.fromList params
    valueOf name = join (Map.lookup name inputMap)
    givens =
      [ ("Parameter '" <> name <> "'", ty, valueOf name)
      | (name, ty) <- extractParamTypes compiled.compiledDecide ]
    assumes =
      [ ("ASSUME '" <> name <> "'", ty, valueOf name)
      | (r, ty) <- extractAssumeParamResolveds compiled.compiledModule compiled.compiledDecide
      , let name = rawNameToText (rawName (getActual r)) ]
    bad (label, ty, mVal) = do
      v <- mVal
      err <- wireFormError mi ty v
      pure (label <> ": " <> err)

-- | Direct AST evaluation (fast path) - for simple types without FnObject.
-- Referenced ASSUMEs are bound via a LET expression /around the inlined body/
-- (not around the call). A closure-based call captures its defining env, so
-- a LetIn wrapping @App fn [...]@ wouldn't reach the body — instead we
-- bind both GIVEN parameters and referenced ASSUMEs as local decls and
-- evaluate the body expression directly.
evaluateDirectAST
  :: CompiledModule
  -> [(Text, Maybe FnLiteral)]            -- ^ GIVEN params (positional for the call)
  -> [(Resolved, Type' Resolved)]         -- ^ ASSUMEs referenced by the body
  -> [(Text, Maybe FnLiteral)]            -- ^ ASSUME values (keyed by name)
  -> TraceLevel
  -> Bool
  -> ExceptT EvaluatorError IO ResponseWithReason
evaluateDirectAST compiled params assumeRefs assumeValues traceLevel includeGraphViz = do
  -- Build once per call: a lookup of every record / enum declaration in
  -- the compiled module so 'fnLiteralToExprTyped' can construct record
  -- literals and enum variants without re-running the typechecker.
  let moduleInfo = buildModuleInfo compiled.compiledAllDeclares
      paramTypes = extractParamTypes compiled.compiledDecide
      paramMap   = Map.fromList [(name, val) | (name, Just val) <- params]
      assumeMap  = Map.fromList [(name, val) | (name, Just val) <- assumeValues]
      MkDecide _ _ (MkAppForm _ _ givenResolveds _) body = compiled.compiledDecide

  argExprs <- forM paramTypes $ \(name, ty) ->
    case fnLiteralToExprTyped moduleInfo ty (Map.lookup name paramMap) of
      Left err ->
        throwError $ InterpreterError ("Parameter '" <> name <> "': " <> err)
      Right e -> pure e

  -- Emit a LocalDecide binding `name = valueExpr` — used for both GIVEN
  -- parameters (from call args) and referenced ASSUMEs. The LocalDecide
  -- reuses the parameter's/ASSUME's own Resolved so the body's refs
  -- (which share the same Unique) resolve to this local binding.
  let mkLocalBinding :: Resolved -> Expr Resolved -> LocalDecl Resolved
      mkLocalBinding r valueExpr = LocalDecide emptyAnno $
        MkDecide emptyAnno
          (MkTypeSig emptyAnno (MkGivenSig emptyAnno []) Nothing)
          (MkAppForm emptyAnno r [] Nothing)
          valueExpr

  assumeBindings <- forM assumeRefs $ \(assumeRes, assumeTy) -> do
    let nm = rawNameToText (rawName (getActual assumeRes))
    case fnLiteralToExprTyped moduleInfo assumeTy (Map.lookup nm assumeMap) of
      Left err ->
        throwError $ InterpreterError ("ASSUME '" <> nm <> "': " <> err)
      Right valueExpr -> pure (mkLocalBinding assumeRes valueExpr)

  -- If there are no ASSUME refs, use the closure-based call — it's the
  -- well-trodden path and semantically equivalent to inlining. When ASSUMEs
  -- are involved, inline the body with LET bindings for both GIVENs and
  -- ASSUMEs so the body sees our local bindings instead of the closure's
  -- captured module-level env (where ASSUMEs are still ValAssumed).
  let funResolved = getFunctionResolved compiled.compiledDecide
      callExpr = case assumeBindings of
        [] -> buildFunctionCallExpr funResolved argExprs
        _  -> let givenBindings = zipWith mkLocalBinding givenResolveds argExprs
              in LetIn emptyAnno (assumeBindings <> givenBindings) body

  -- Configure evaluation with tracing based on trace level
  let evalTracePolicy = case traceLevel of
        TraceNone -> apiDefaultPolicy
        TraceFull -> TracePolicy
          { evalDirectiveTrace = TracePolicy.CollectTrace (TracePolicy.TraceOptions TracePolicy.TextTrace TracePolicy.ApiResponse GraphViz.defaultGraphVizOptions)
          , evaltraceDirectiveTrace = TracePolicy.CollectTrace (TracePolicy.TraceOptions TracePolicy.TextTrace TracePolicy.ApiResponse GraphViz.defaultGraphVizOptions)
          }

  -- Evaluate the expression directly using the precompiled module
  fixedNow <- liftIO Eval.readFixedNowEnv
  evalConfig <- liftIO $ Eval.resolveEvalConfig fixedNow evalTracePolicy

  -- Pass the pre-computed import environment
  -- The module's own definitions are evaluated fresh each time, but imports
  -- need their References to be pre-allocated
  mResult <- liftIO $ Eval.execEvalExprInContextOfModule
    evalConfig
    compiled.compiledEntityInfo
    callExpr
    (compiled.compiledImportEnv, compiled.compiledModule)

  -- Handle result
  case mResult of
    Nothing -> throwError $ InterpreterError "L4: Expression evaluation failed."
    Just Eval.MkEvalDirectiveResult{result, trace} ->
      handleEvalResultDirect compiled.compiledUndeclared compiled.compiledEntityInfo result trace traceLevel includeGraphViz compiled.compiledModule

-- | Handle evaluation result (simplified version for direct evaluation)
handleEvalResultDirect
  :: UndeclaredNames
  -> EntityInfo
  -> Eval.EvalDirectiveValue
  -> Maybe EvalTrace
  -> TraceLevel
  -> Bool
  -> Module Resolved
  -> ExceptT EvaluatorError IO ResponseWithReason
handleEvalResultDirect undeclared ei result trace traceLevel includeGraphViz mModule = case result of
  Eval.Assertion _ -> throwError $ InterpreterError "L4: Got an assertion instead of a normal result."
  Eval.Reduction (Eval.ReducedErrored evalExc) -> throwError $ InterpreterError $ evalExceptionText undeclared evalExc
  Eval.Reduction (Eval.ReducedRefused r) -> throwError $ EvaluatorRefused r.message
  Eval.Reduction (Eval.Reduced val) -> do
    r <- nfToFnLiteral ei val
    pure $ ResponseWithReason
      { fnResult = Map.singleton "value" r
      , reasoning = case traceLevel of
          TraceNone -> emptyTree
          TraceFull -> buildReasoningTree trace
      , graphviz =
          if includeGraphViz && traceLevel == TraceFull
            then
              fmap
                ( \tr ->
                    GraphVizResponse
                      { dot = GraphViz.traceToGraphViz GraphViz.defaultGraphVizOptions (Just mModule) tr
                      }
                )
                trace
            else Nothing
      }

-- | An out-of-scope error for a name that an expression reads is not an error
-- that refuses a deploy: it's how the type checker reports references the
-- compiler turns into implicit ASSUME parameters (see
-- 'extractImplicitAssumeParams' in "Compiler"). One whose type is TYPE is a type
-- name that nothing declares, which is genuine and refuses the deploy, as does
-- every other error ('Compiler.processTypecheckedFile').
isOutOfScope :: CheckError -> Bool
isOutOfScope (OutOfScopeError _ Type{}) = False
isOutOfScope OutOfScopeError{}          = True
isOutOfScope _                          = False

-- | The files that a file's check shows reading names they never declare: the
-- file itself and every file it imports, directly or not. Each is named by its
-- path in the bundle, each name as it is written, and with the modules its
-- IMPORTs name that resolve to nothing, as 'typecheckAndEvalBundle' gives them
-- (importing file, module). In a deployed bundle these are a file's only errors
-- ('isOutOfScope'): any other refuses the deploy.
undeclaredNamesOf :: ModuleContext -> [(FilePath, Text)] -> Rules.TypeCheckResult -> UndeclaredNames
undeclaredNamesOf moduleContext unresolved tc =
  Map.fromList
    [ (uri, Undeclared file names (nubOrd [ "`" <> modName <> "`" | (importer, modName) <- unresolved, Text.pack importer == file ]))
    | m <- tc : Rules.transitiveDependencies tc
    , let uri = Rules.moduleUriOf m
          file = Map.findWithDefault (lastSegment uri) uri bundleFiles
          names = nubOrd [ backquoted n | MkCheckErrorWithContext{kind = kind@(OutOfScopeError n _)} <- m.errors, isOutOfScope kind ]
    , not (null names)
    ]
  where
    -- the bundle's files are registered as @./<path>@ ('typecheckAndEvalBundle')
    bundleFiles = Map.fromList
      [ (normalizedFilePathToUri (toNormalizedFilePath ("./" <> path)), Text.pack path)
      | path <- Map.keys moduleContext ]

-- | The last part of a module's URI, its file's name, for a module that is
-- not one of the bundle's files.
lastSegment :: NormalizedUri -> Text
lastSegment = Text.takeWhileEnd (/= '/') . getUri . fromNormalizedUri

-- | A name in backquotes, as the messages write names; one that needs them to
-- be read as one name already has them.
backquoted :: LayoutPrinter a => a -> Text
backquoted n = let t = Print.prettyLayout n in if "`" `Text.isPrefixOf` t then t else "`" <> t <> "`"

-- | What a call answers when its evaluation reaches a name that has no value
-- because of a name a file reads and never declares, which the deploy tolerates
-- ('isOutOfScope'). Either the name is one of those, or it is defined in a file
-- that reads one, which is not evaluated ('Rules.evaluable'): the rule that
-- builds a file's heap needs its 'Rules.SuccessfulTypeCheck', so such a file is
-- left out of the environment of every file that imports it. When the file has
-- an IMPORT that resolves to nothing, the answer names that module too, since
-- the name may have been meant to come from it: the service's log names it as
-- well, but not every log shows that field. 'Nothing' for any other name, which
-- is not in scope because of a fault of the evaluator's.
--
-- The evaluator reports both as a name that is not in scope, which it calls an
-- internal error and asks to be reported as a bug, and a call answered that
-- until this was added (smucclaw/l4-ide#1025).
notInScopeAnswer :: UndeclaredNames -> Resolved -> Maybe Text
notInScopeAnswer undeclared r = case r of
  OutOfScope u _ ->
    let d = Map.findWithDefault (Undeclared (lastSegment u.moduleUri) [] []) u.moduleUri undeclared
    in Just $ backquoted r <> " is read in " <> d.undeclaredFile <> " and never declared, so it has no value, even when the call gives it one. "
         <> advice d "it" ", as a GIVEN or an ASSUME"
  _ -> do
    d <- Map.lookup (getUnique r).moduleUri undeclared
    let them = case d.undeclaredNames of
          [_] -> "it"
          _ -> "them"
    Just $ backquoted r <> " is defined in " <> d.undeclaredFile <> ", which is not evaluated, because it reads "
      <> listed d.undeclaredNames <> " and never declares " <> them <> ". "
      <> advice d them ""
  where
    advice d them how = case d.undeclaredMissing of
      [] -> "Declare " <> them <> " in " <> d.undeclaredFile <> how <> (if Text.null how then "" else ",") <> " and deploy again."
      missing ->
        let (which, that) = case missing of
              [_] -> ("which is", "that module")
              _ -> ("which are", "those modules")
        in d.undeclaredFile <> " imports " <> listed missing <> ", " <> which
             <> " neither a file of the deployment nor a module of the standard library. "
             <> "Add " <> that <> " to the deployment, or declare " <> them <> " in " <> d.undeclaredFile <> how <> ", and deploy again."
    listed = \case
      [] -> ""
      [n] -> n
      ns -> Text.intercalate ", " (init ns) <> " and " <> last ns

-- | The words for an evaluation that stopped with an exception: the evaluator's
-- own, except for a name that has no value because of a name a file reads and
-- never declares ('notInScopeAnswer').
evalExceptionText :: UndeclaredNames -> EvalException -> Text
evalExceptionText undeclared = \case
  InternalEvalException (RuntimeScopeError r)
    | Just why <- notInScopeAnswer undeclared r -> why
  exc -> Text.unlines (Eval.prettyEvalException exc)

-- | A deployed file evaluated on top of its imports' heaps, as
-- 'Rules.GetLazyEvaluationDependencies' evaluates it: the environment its
-- functions are called in, and its directives' results.
--
-- That rule needs the file's 'Rules.SuccessfulTypeCheck', which a file whose
-- only errors are names it reads and never declares does not have, though the
-- deploy tolerates them ('isOutOfScope'). Such a file is evaluated here on top
-- of its imports' heaps all the same, as the rule would have evaluated it, so
-- that a call that reads nothing undeclared is answered, and a call that reads
-- an undeclared name is told which ('notInScopeAnswer'). Before, such a file had
-- no environment, and a call that reached a name from any of its imports, sound
-- ones included, answered an internal error. An import of the file that itself
-- has such errors is still left out, as the rule leaves it out.
evaluateDeployedFile :: Eval.EvalConfig -> NormalizedUri -> Action (Maybe (EvalEnv.Environment, [Eval.EvalDirectiveResult]))
evaluateDeployedFile evalConfig uri =
  Shake.use (Shake.AttachCallStack [uri] Rules.GetLazyEvaluationDependencies) uri >>= \case
    Just evaluated -> pure (Just evaluated)
    Nothing -> Shake.use Rules.TypeCheck uri >>= \case
      Just tc | not (null tc.errors), all (isOutOfScope . (.kind)) tc.errors -> do
        imports <- maybe [] (map (.moduleUri)) <$> Shake.use Rules.GetImports uri
        deps <- catMaybes . toList <$> Shake.uses Rules.GetLazyEvaluationDependenciesFile (filter (/= uri) imports)
        let environment = mconcat (map fst deps)
        (ownEnv, ownDirectives) <- liftIO (Eval.execEvalModuleWithEnv evalConfig tc.entityInfo environment tc.module')
        pure (Just (ownEnv <> environment, ownDirectives))
      _ -> pure Nothing

-- | Wrapper-based evaluation (fallback for FnObject parameters)
-- Uses JSONDECODE to handle complex record types
evaluateWithWrapper
  :: FilePath
  -> FunctionDeclaration
  -> CompiledModule
  -> Text  -- ^ Original source text
  -> ModuleContext  -- ^ Module context for IMPORT resolution
  -> [(Text, Maybe FnLiteral)]
  -> TraceLevel
  -> Bool
  -> ExceptT EvaluatorError IO ResponseWithReason
evaluateWithWrapper filepath fnDecl compiled sourceText modContext params traceLevel includeGraphViz = do
  -- Extract parameter types from the compiled function definition
  let givenParamTypes = maybeSynonymHeads compiled.compiledAllDeclares (extractParamTypes compiled.compiledDecide)
      assumeParamTypes = maybeSynonymHeads compiled.compiledAllDeclares
        (extractAssumeParamTypes compiled.compiledModule compiled.compiledDecide)

  -- Convert input parameters to JSON
  inputJson <- paramsToJson (todateReadable (givenParamTypes <> assumeParamTypes) params)

  -- Generate wrapper code using existing code generation
  genCode <- case generateEvalWrapper fnDecl.name givenParamTypes assumeParamTypes inputJson traceLevel of
    Left err -> throwError $ InterpreterError err
    Right gc -> pure gc

  -- The wrapper contains JSONDECODE and function application
  -- We evaluate the wrapper in the context of the precompiled module
  -- This avoids re-parsing and re-typechecking the main module
  (errs, mEvalRes) <- liftIO $ evaluateWrapperInContext genCode.answerShape filepath genCode.generatedWrapper sourceText modContext

  -- Handle result
  case mEvalRes of
    Nothing -> throwError $ InterpreterError (mconcat errs)
    Just [Eval.MkEvalDirectiveResult{result, trace}] ->
      handleEvalResult compiled.compiledUndeclared compiled.compiledEntityInfo result trace fnDecl.name genCode params traceLevel includeGraphViz compiled.compiledModule
    Just [] -> throwError $ InterpreterError "L4: No #EVAL found in the program."
    Just _xs -> throwError $ InterpreterError "L4: More than ONE #EVAL found in the program."

-- | The inputs with each DATE the wrapper reads with TODATE written as TODATE
-- reads it. The wrapper reads a DATE input, written out at its head, with
-- TODATE ('Backend.MaybeLift.stringConversionFn'), and every other DATE with
-- JSONDECODE, which reads more forms ('jsonDateText'), the ones the check
-- before routing lets through. So such an input is written as the date it
-- reads, "2026-01-05" for "2026-1-5", and both paths read the same dates.
todateReadable :: [(Text, Type' Resolved)] -> [(Text, Maybe FnLiteral)] -> [(Text, Maybe FnLiteral)]
todateReadable types = map \(name, v) -> case (lookup name types, v) of
  (Just ty, Just (FnLitString s))
    | stringConversionFn ty == Just "TODATE"
    , Nothing <- parseDateText s
    , Just day <- jsonDateText s -> (name, Just (FnLitString (Text.textShow day)))
  _ -> (name, v)

-- | Evaluate wrapper code in the context of a precompiled module
-- This combines the wrapper (small) with the precompiled module and evaluates
evaluateWrapperInContext
  :: AnswerShape  -- ^ how the wrapper's #EVAL delivers the answer
  -> FilePath
  -> Text  -- ^ Wrapper code containing #EVAL directive
  -> Text  -- ^ Original source text (preserves layout)
  -> ModuleContext  -- ^ Module context for IMPORT resolution
  -> IO ([Text], Maybe [Eval.EvalDirectiveResult])
evaluateWrapperInContext shape filepath wrapperCode sourceText modContext = do
  -- Use original source text to preserve layout-sensitive formatting
  -- L4 is layout-sensitive (like Python), so prettyLayout can break indentation
  -- We filter IDE directives (#EVAL, #TRACE, etc.) using text-based filtering
  let filteredSource = filterIdeDirectivesText sourceText
      combinedProgram = filteredSource <> wrapperCode

  -- Evaluate the combined program using the original module context
  -- This ensures IMPORT statements can be resolved correctly
  evaluateModule shape filepath combinedProgram modContext

-- | Filter IDE directives from source text while preserving layout
-- Removes lines starting with #EVAL, #TRACE, #EVALTRACE, #ASSERT, #CHECK
-- Also removes continuation lines for multiline directives (#TRACE ... WITH)
-- A continuation line is one that:
-- 1. Immediately follows a directive line or another continuation
-- 2. Is more indented than the directive line (or is a blank/comment line)
filterIdeDirectivesText :: Text -> Text
filterIdeDirectivesText = Text.unlines . filterLines . Text.lines
  where
    -- Filter lines, tracking whether we're inside a multiline directive
    filterLines :: [Text] -> [Text]
    filterLines = go Nothing
      where
        -- mIndent = Nothing: not in a directive
        -- mIndent = Just indent: in a directive with given base indentation
        go :: Maybe Int -> [Text] -> [Text]
        go _ [] = []
        go mIndent (line:rest)
          | isDirectiveLine line =
              -- Start of a directive - skip it and enter directive state
              let baseIndent = lineIndentation line
              in go (Just baseIndent) rest
          | Just baseIndent <- mIndent, isContinuationLine baseIndent line =
              -- Continuation of a multiline directive - skip it
              go mIndent rest
          | otherwise =
              -- Not a directive or continuation - keep it and reset state
              line : go Nothing rest

    -- Check if line starts a directive (with optional leading whitespace)
    -- Also matches @desc annotations since they annotate the following directive
    -- and become orphaned when the directive is removed.
    isDirectiveLine :: Text -> Bool
    isDirectiveLine line =
      let stripped = Text.stripStart line
      in any (`Text.isPrefixOf` stripped)
           ["#EVAL", "#EVALTRACE", "#TRACE", "#ASSERT", "#CHECK", "@desc"]

    -- Check if line is a continuation of a multiline directive
    -- Continuation lines are either:
    -- 1. More indented than the base directive
    -- 2. Empty or whitespace-only (blank lines within directive)
    -- 3. Comment-only lines (starting with --) that are more indented
    isContinuationLine :: Int -> Text -> Bool
    isContinuationLine baseIndent line
      | Text.all isSpace line = True  -- Blank line - include in directive block
      | lineIndentation line > baseIndent = True  -- More indented = continuation
      | otherwise = False

    -- The width of a line's indentation, in columns, counted as the lexer and
    -- the parser count them. Whitespace is every character 'isSpace' accepts,
    -- as it is to the lexer: a non-breaking space and a form feed are
    -- whitespace, and so a line that holds nothing else, the "\r" of a blank
    -- line in a CRLF file among them, is blank. A tab brings the width to the
    -- next multiple of eight, and every other whitespace character adds one
    -- column. So this filter and the parser agree on whether a line is
    -- indented further than a directive.
    lineIndentation :: Text -> Int
    lineIndentation = Text.foldl' advance 0 . Text.takeWhile isSpace
      where
        advance width '\t' = width + 8 - width `mod` 8
        advance width _    = width + 1

-- | Convert FnLiteral parameters to Aeson.Value
-- Missing parameters (Nothing) become FnUnknown -> Aeson.Null for partial evaluation
paramsToJson :: (Monad m) => [(Text, Maybe FnLiteral)] -> ExceptT EvaluatorError m Aeson.Value
paramsToJson params =
  let pairs = [(name, fnLiteralToJson (maybe FnUnknown id mVal)) | (name, mVal) <- params]
  in pure $ Aeson.object [(Aeson.fromText k, v) | (k, v) <- pairs]

-- | Convert FnLiteral to Aeson.Value
fnLiteralToJson :: FnLiteral -> Aeson.Value
fnLiteralToJson = \case
  FnLitInt i -> Aeson.Number (fromIntegral i)
  FnLitDouble d -> Aeson.Number (realToFrac d)
  FnLitBool b -> Aeson.Bool b
  FnLitString s -> Aeson.String s
  FnArray arr -> Aeson.Array (Vector.fromList (map fnLiteralToJson arr))
  FnObject fields -> Aeson.object [(Aeson.fromText k, fnLiteralToJson v) | (k, v) <- fields]
  FnUncertain -> Aeson.Null
  FnUnknown -> Aeson.Null

-- | Handle the result of a generated wrapper.
--
-- The wrapper answers @JUST answer@, or @NOTHING@ when it could not call the
-- function (see 'AnswerShape'). That envelope is taken apart here, at the
-- 'Eval.Value' level, and the answer inside it is then handled exactly as the
-- direct path handles its own, by 'handleEvalResultDirect'. Taking it apart
-- after conversion does not work: 'valueToFnLiteral' dissolves every @JUST@,
-- the envelope's included, so @JUST NOTHING@ arrived as no value at all and
-- @JUST (LIST x)@ as a one-element list that was then unwrapped to @x@
-- (smucclaw/l4-ide#1003).
--
-- So a top-level answer that converts to 'FnUnknown' is returned as @null@
-- with status 200, as on the direct path. Before the fix for #1003 this
-- path's handler refused it with "Evaluation produced unknown value";
-- dropping that refusal is deliberate.
-- 'FnUnknown' at the top level is now @NOTHING@ or @JUST NOTHING@, which are
-- answers: refusing it here would refuse on this path an answer the direct
-- path gives. "Could not compute" does not arrive as @null@ on either path:
-- an evaluation that raises is a 'Eval.ReducedErrored' reduction, and is
-- answered with an error, and one that refuses is a 'Eval.ReducedRefused'
-- reduction, and is answered with the refusal ('EvaluatorRefused'). Nor can
-- the top-level value be the evaluator's 'Eval.Omitted' truncation marker:
-- 'Eval.nf' starts at depth 'maximumStackSize' (200) and marks 'Eval.Omitted'
-- only below depth 0. The direct path's answer is read from depth 200, and so
-- is the answer inside this path's envelope, since 'evaluateModule' sets
-- 'Eval.answerInJust' for a 'WrappedInJust' wrapper. 'Eval.Omitted' appears
-- only nested, as the @null@s that end a list answer cut short at the README's
-- limit on list answers.
handleEvalResult
  :: UndeclaredNames
  -> EntityInfo
  -> Eval.EvalDirectiveValue
  -> Maybe EvalTrace
  -> Text  -- ^ the function's name, for a NOTHING no input explains
  -> GeneratedCode
  -> [(Text, Maybe FnLiteral)]  -- ^ the request's inputs, to say why a NOTHING came back
  -> TraceLevel
  -> Bool
  -> Module Resolved
  -> ExceptT EvaluatorError IO ResponseWithReason
handleEvalResult undeclared ei result trace fnName genCode params traceLevel includeGraphViz mModule = do
  answer <- case (genCode.answerShape, result) of
    (WrappedInJust, Eval.Reduction (Eval.Reduced envelope)) ->
      Eval.Reduction . Eval.Reduced <$> openEnvelope envelope
    _ -> pure result
  handleEvalResultDirect undeclared ei answer trace traceLevel includeGraphViz mModule
  where
    openEnvelope = \case
      Eval.MkNF (Eval.ValConstructor con [inner])
        | getUnique con == TypeCheck.justUnique -> pure inner
      Eval.MkNF (Eval.ValConstructor con [])
        | getUnique con == TypeCheck.nothingUnique -> throwError (wrapperDeclined fnName genCode params)
      _ -> throwError $ InterpreterError "L4: the generated wrapper answered neither JUST nor NOTHING."

-- | Why a wrapper answered NOTHING. It does so without calling the function
-- for one of the two reasons given at 'requiredInputs': a required input is
-- absent, which here means left out, @null@ or @{}@; or a required DATE, TIME
-- or DATETIME string does not parse. A value of the wrong JSON type is not
-- one of them: it stops JSONDECODE with an error of its own. An absent input
-- is reported with the message the direct path gives for it. When both happen,
-- the absent input is named, though the wrapper may have stopped earlier, at
-- a string it could not parse.
wrapperDeclined :: Text -> GeneratedCode -> [(Text, Maybe FnLiteral)] -> EvaluatorError
wrapperDeclined fnName genCode params = InterpreterError $
  case (filter (absent . valueOf) required, if null failing then unparsed else failing) of
    (input : _, _) -> label input <> ": missing required parameter"
    ([], [(input, ty, s)]) -> label input <> ": could not read " <> Text.textShow s <> " as a " <> ty
    ([], candidates@(_ : _)) ->
      "One of these inputs could not be read: "
        <> Text.intercalate ", " [ label input <> " as a " <> ty | (input, ty, _) <- candidates ]
    -- Defensive: no request is known to reach this. A wrapper answers NOTHING
    -- only for a required input that is absent or a temporal string it cannot
    -- parse, and both are caught above; a value of the wrong JSON type stops
    -- JSONDECODE with an error of its own before the envelope is read. No
    -- test pins this message.
    ([], []) ->
      "L4: the generated wrapper did not call '" <> fnName
        <> "', and no input explains why. The inputs it checked: "
        <> (if null required then "none" else Text.intercalate ", " (map label required))
        <> "."
  where
    required = genCode.requiredInputs
    valueOf input = join (lookup input.inputName params)
    unparsed =
      [ (input, ty, s)
      | input <- required, Just ty <- [input.parsedAs], Just (FnLitString s) <- [valueOf input] ]
    -- The wrapper's own parsers, those of TODATE, TOTIME and TODATETIME, pick
    -- out the string that failed, so that with two such inputs this does not
    -- blame one the wrapper had read. The check before routing now refuses such
    -- a string first ('scalarFormError'), in words that start the same, so
    -- this is reached only if the two disagree.
    failing = [ c | c@(_, ty, s) <- unparsed, not (parses ty s) ]
    parses = \case
      "DATE"     -> isJust . parseDateText
      "TIME"     -> isJust . parseTimeText
      "DATETIME" -> isJust . parseDatetimeText
      _          -> const False
    -- the direct path's labels ('evaluateDirectAST')
    label input
      | input.isRuleGiven = "Parameter '" <> input.inputName <> "'"
      | otherwise = "ASSUME '" <> input.inputName <> "'"
    absent = \case
      Nothing          -> True
      Just FnUnknown   -> True
      Just FnUncertain -> True
      Just _           -> False

createFunction ::
  FilePath ->
  FunctionDeclaration ->
  Text ->
  ModuleContext ->
  IO (RunFunction, Maybe CompiledModule)
createFunction filepath fnDecl fnImpl moduleContext = do
  -- Try to precompile for fast path
  let funRawName = mkNormalName fnDecl.name
  precompileResult <- precompileModule filepath fnImpl moduleContext funRawName

  case precompileResult of
    Right compiled -> do
      -- Fast path: use precompiled module
      -- Capture fnImpl and moduleContext in the closure for wrapper fallback
      let runFn = RunFunction
            { runFunction = \params' _outFilter traceLevel includeGraphViz ->
                evaluateWithCompiled filepath fnDecl compiled fnImpl moduleContext params' traceLevel includeGraphViz
            }
      pure (runFn, Just compiled)

    Left _err -> do
      -- Slow path fallback: use original implementation
      let runFn = RunFunction
            { runFunction = \params' _outFilter traceLevel includeGraphViz -> do
                -- 1. Typecheck original source to get function signature
                (initErrs, mTcRes) <- typecheckModule filepath fnImpl moduleContext

                tcRes <- case mTcRes of
                  Nothing -> throwError $ InterpreterError (mconcat initErrs)
                  Just tcRes -> pure tcRes

                -- 2. Get function definition and extract parameter types.
                -- The entry module's own declarations are all this path has, as in
                -- precompileModule's single-file fallback. It runs only after
                -- precompileModule failed, and that fails only where typecheckModule
                -- or getFunctionDefinition does (buildImportEnvironment falls back
                -- to an empty environment instead). Both are repeated here with the
                -- same arguments, so a request stops before it reaches the wrapper.
                funDecide <- getFunctionDefinition funRawName tcRes.module'
                let givenParamTypes = maybeSynonymHeads (moduleDeclaresOnly tcRes.module') (extractParamTypes funDecide)
                    assumeParamTypes = maybeSynonymHeads (moduleDeclaresOnly tcRes.module')
                      (extractAssumeParamTypes tcRes.module' funDecide)

                -- 3. Filter IDE directives from the original source text
                -- L4 is layout-sensitive, so we must preserve the original formatting
                let filteredSource = filterIdeDirectivesText fnImpl

                -- 4. Convert input parameters to JSON
                inputJson <- paramsToJson params'

                -- 5. Generate wrapper code
                genCode <- case generateEvalWrapper fnDecl.name givenParamTypes assumeParamTypes inputJson traceLevel of
                  Left err -> throwError $ InterpreterError err
                  Right gc -> pure gc

                -- 6. Concatenate: filtered source + generated wrapper
                let l4Program = filteredSource <> genCode.generatedWrapper

                -- 7. Evaluate
                (errs, mEvalRes) <- evaluateModule genCode.answerShape filepath l4Program moduleContext

                -- 8. Handle result
                case mEvalRes of
                  Nothing -> throwError $ InterpreterError (mconcat errs)
                  Just [Eval.MkEvalDirectiveResult{result, trace}] ->
                    handleEvalResult (undeclaredNamesOf moduleContext [] tcRes) tcRes.entityInfo result trace fnDecl.name genCode params' traceLevel includeGraphViz tcRes.module'
                  Just [] -> throwError $ InterpreterError "L4: No #EVAL found in the program."
                  Just _xs -> throwError $ InterpreterError "L4: More than ONE #EVAL found in the program."
            }
      pure (runFn, Nothing)

-- | Create a 'RunFunction' from an already-compiled module.
-- Source text and module context are captured in the closure (once per file)
-- rather than stored in every CompiledModule, to reduce retained memory.
createRunFunctionFromCompiled :: FilePath -> FunctionDeclaration -> CompiledModule -> Text -> ModuleContext -> RunFunction
createRunFunctionFromCompiled filepath fnDecl compiled sourceText modContext =
  RunFunction
    { runFunction = \params' _outFilter traceLevel includeGraphViz ->
        evaluateWithCompiled filepath fnDecl compiled sourceText modContext params' traceLevel includeGraphViz
    }

-- | Extract parameter names and types from a DECIDE's GIVEN clause
extractParamTypes :: Decide Resolved -> [(Text, Type' Resolved)]
extractParamTypes (MkDecide _ (MkTypeSig _ (MkGivenSig _ typedNames) _) _ _) =
  mapMaybe extractTypedName typedNames
  where
    extractTypedName (MkOptionallyTypedName _ resolved (Just ty)) =
      Just (rawNameToText (rawName $ getActual resolved), ty)
    extractTypedName (MkOptionallyTypedName _ resolved Nothing) =
      -- Try to get type from resolved info
      case getAnno (getName resolved) ^. #extra % #resolvedInfo of
        Just (TypeInfo ty _) -> Just (rawNameToText (rawName $ getActual resolved), ty)
        _ -> Nothing

-- | Find the first function with the given name in the module.
getFunctionDefinition :: (Monad m) => RawName -> Module Resolved -> ExceptT EvaluatorError m (Decide Resolved)
getFunctionDefinition name (MkModule _ _ sect) = case goSection sect of
  Nothing -> throwError $ InterpreterError $ "L4: No function with name " <> prettyLayout name <> " found."
  Just dec -> pure dec
 where
  goSection (MkSection _ _ _ decls) =
    listToMaybe $ mapMaybe (goTopDecl) decls

  rawNameOfDecide = rawNameToText . rawName . getActual . nameOf

  goTopDecl = \case
    Decide _ dec ->
      if rawNameOfDecide dec == rawNameToText name
        then Just dec
        else Nothing
    Declare _ _ -> Nothing
    Assume _ _ -> Nothing
    Directive _ _ -> Nothing
    Import _ _ -> Nothing
    Section _ s -> goSection s
    Timezone _ _ -> Nothing

  nameOf (MkDecide _ _ (MkAppForm _ n _ _) _) = n

-- | Build the evaluator Environment for imported modules
-- This evaluates all imports and returns their combined environment
-- so that execEvalExprInContextOfModule can reference imported definitions
buildImportEnvironment
  :: FilePath
  -> Text
  -> ModuleContext
  -> EntityInfo
  -> IO EvalEnv.Environment
buildImportEnvironment filepath source moduleContext _entityInfo = do
  fixedNow <- Eval.readFixedNowEnv
  evalConfig <- Eval.resolveEvalConfig fixedNow apiDefaultPolicy

  result <- oneshotL4ActionAndErrorsIn bundleScope evalConfig filepath $ \nfp -> do
    let uri = normalizedFilePathToUri nfp
    -- Add all module files as virtual files for IMPORT resolution
    -- Note: embedded libraries are resolved by the import resolver's embedded
    -- tier (the only library tier 'bundleScope' leaves), which
    -- 'Shake.getVirtualFile' serves from a pure map; no need to register
    -- them as virtual files here.
    forM_ (Map.toList moduleContext) $ \(path, content) -> do
      let modulePath = toNormalizedFilePath ("./" <> path)
      _ <- Shake.addVirtualFile modulePath content
      pure ()
    -- Add the main file
    _ <- Shake.addVirtualFile nfp source
    -- The file on top of its imports' heaps, as (Environment, [EvalDirectiveResult])
    evaluateDeployedFile evalConfig uri

  case result of
    (_errs, Just (importEnv, _dirResults)) ->
      -- Successfully built import environment
      pure importEnv
    (_errs, Nothing) ->
      -- Fall back to empty environment if evaluation fails
      pure emptyEnvironment

-- ----------------------------------------------------------------------------
-- Helpers and other non-generic functions
-- ----------------------------------------------------------------------------

nfToFnLiteral :: (Monad m) => EntityInfo -> Eval.NF -> ExceptT EvaluatorError m FnLiteral
nfToFnLiteral ei (Eval.MkNF v) = valueToFnLiteral ei v
nfToFnLiteral _  Eval.Omitted  = pure FnUnknown

valueToFnLiteral :: (Monad m) => EntityInfo -> Eval.Value Eval.NF -> ExceptT EvaluatorError m FnLiteral
valueToFnLiteral ei = \case
  Eval.ValNumber i ->
    pure $ case isInteger i of
      Just int -> FnLitInt int
      Nothing -> FnLitDouble $ fromRational i
  Eval.ValDate day ->
    pure $ FnLitString (Text.textShow day)
  Eval.ValTime tod ->
    pure $ FnLitString (Text.textShow tod)
  Eval.ValDateTime utc _tzName ->
    pure $ FnLitString (Text.textShow utc)
  Eval.ValString t -> pure $ FnLitString t
  Eval.ValNil -> pure $ FnArray []
  Eval.ValCons v1 v2 -> nfToFnLiteral ei v1 >>= \ l1 -> listToFnLiteral ei (DList.singleton l1) v2
  Eval.ValClosure{} -> throwError $ InterpreterError "#EVAL produced function closure."
  Eval.ValNullaryBuiltinFun{} -> throwError $ InterpreterError "#EVAL produced builtin closure."
  Eval.ValBinaryBuiltinFun{} -> throwError $ InterpreterError "#EVAL produced function closure."
  Eval.ValUnaryBuiltinFun{} -> throwError $ InterpreterError "#EVAL produced builtin closure."
  Eval.ValTernaryBuiltinFun{} -> throwError $ InterpreterError "#EVAL produced builtin closure."
  Eval.ValPartialTernary{} -> throwError $ InterpreterError "#EVAL produced partial closure."
  Eval.ValPartialTernary2{} -> throwError $ InterpreterError "#EVAL produced partial closure."
  -- Deontic values: serialize as structured JSON objects
  Eval.ValObligation _env party action due _followup _lest -> do
    partyLit <- serializeParty ei party
    let actionLit = serializeRAction action
    dueLit <- serializeDue ei due
    pure $ FnObject
      [ ("OBLIGATION", FnObject
          [ ("party", partyLit)
          , ("modal", actionLit.modal)
          , ("action", actionLit.actionPat)
          , ("deadline", dueLit)
          ])
      ]

  Eval.ValBreached reason -> do
    reasonLit <- serializeBreachReason ei reason
    pure $ FnObject [("BREACH", reasonLit)]

  Eval.ValROp _env op left right -> do
    leftLit <- serializeEitherValue ei left
    rightLit <- serializeEitherValue ei right
    let opStr = case op of
          Eval.ValROr  -> "OR" :: Text
          Eval.ValRAnd -> "AND"
    pure $ FnObject
      [ (opStr, FnArray [leftLit, rightLit])
      ]

  Eval.ValEnvironment{} -> throwError $ InterpreterError "#EVAL produced environment."
  Eval.ValUnappliedConstructor name ->
    pure $ FnLitString $ prettyLayout name
  -- NOTHING is the absence of a value, and JSON spells that null.
  -- Emitting the string "NOTHING" made an optional field's empty case
  -- indistinguishable from a genuine string answer, and made
  -- `MAYBE NUMBER` unusable for exactly the job it is for: saying that
  -- a limit does not apply without naming a number that could be
  -- mistaken for one.
  --
  -- NOTHING and JUST are recognised by their uniques, not their names: a
  -- rule may declare its own constructor called @Nothing@ or @Just@, and
  -- that is an answer, not the absence of one.
  Eval.ValConstructor resolved []
    | getUnique resolved == TypeCheck.nothingUnique -> pure FnUnknown
  Eval.ValConstructor resolved [] ->
    -- Special case boolean constructors (preserve original casing for others)
    let name = constructorText resolved
     in case Text.toUpper name of
          "TRUE" -> pure $ FnLitBool True
          "FALSE" -> pure $ FnLitBool False
          -- Other nullary constructors become strings (original casing preserved)
          _ -> pure $ FnLitString name
  -- JUST x is x. The Maybe wrapper is L4's, not the caller's, and wrapping it
  -- in an object would make every optional field a tagged union the client has
  -- to unwrap. This matches 'L4.Evaluate.ValueLazyJSON', which @l4 batch --json@ uses.
  Eval.ValConstructor resolved [v]
    | getUnique resolved == TypeCheck.justUnique -> nfToFnLiteral ei v
  Eval.ValConstructor resolved vals -> do
    lits <- traverse (nfToFnLiteral ei) vals
    let name = constructorText resolved
        fieldNames = lookupFieldNames ei resolved
    pure $ case fieldNames of
      Just names | length names == length lits ->
        -- Constructor has named fields: produce an object with field names
        FnObject
          [ (name, FnObject (zip names lits))
          ]
      _ ->
        -- No field names available or count mismatch: fall back to array
        FnObject
          [ (name, FnArray lits)
          ]
  Eval.ValAssumed var ->
    throwError $ InterpreterError $ "#EVAL produced ASSUME: " <> prettyLayout var

-- | A constructor's name, as a JSON payload should carry it.
--
-- NOT 'prettyLayout': that renders a 'Name' as L4 /source/, so an identifier
-- with spaces in it comes back backtick-quoted — and this value is compared by
-- clients against the @enum@ the service itself declared in its
-- @returnSchema@, which is built by 'L4.FunctionSchema.resolvedNameText' and
-- carries no backticks. So the service was handing out a schema and then
-- returning values that fail it: declared
-- @\"financial statements reviewed by an independent public accountant\"@,
-- returned
-- @\"\`financial statements reviewed by an independent public accountant\`\"@.
--
-- 'getActual' rather than 'getOriginal', matching 'L4.FunctionSchema', so that
-- the two agree by construction rather than by coincidence.
constructorText :: Resolved -> Text
constructorText = rawNameToText . rawName . getActual

-- | Look up field names for a constructor from the EntityInfo.
-- Returns 'Just' field names if the constructor has named fields, 'Nothing' otherwise.
-- First tries Unique-based lookup (fast, works for direct evaluation path),
-- then falls back to name-based lookup (for wrapper evaluation path where
-- re-typechecking generates different Uniques).
lookupFieldNames :: EntityInfo -> Resolved -> Maybe [Text]
lookupFieldNames ei resolved =
  case Map.lookup (getUnique resolved) ei of
    Just (_name, TypeCheck.KnownTerm conType Constructor) ->
      extractNonEmpty conType
    _ ->
      -- Fallback: search by name (wrapper path generates fresh Uniques)
      let targetName = nameToText (getActual resolved)
       in listToMaybe $ mapMaybe (matchByName targetName) (Map.elems ei)
  where
    extractNonEmpty conType =
      let names = extractFieldNamesFromType conType
       in if null names then Nothing else Just names
    matchByName target (name, TypeCheck.KnownTerm conType Constructor)
      | nameToText name == target = extractNonEmpty conType
    matchByName _ _ = Nothing

-- | Extract field names from a constructor's function type.
-- The constructor type is typically: forall args. (field1: Type1, field2: Type2, ...) -> ResultType
extractFieldNamesFromType :: Type' Resolved -> [Text]
extractFieldNamesFromType ty = case ty of
  Forall _ _ innerTy -> extractFieldNamesFromType innerTy
  Fun _ argTypes _resultTy -> mapMaybe getFieldName argTypes
  _ -> []
  where
    getFieldName :: OptionallyNamedType Resolved -> Maybe Text
    getFieldName (MkOptionallyNamedType _ maybeName _ty) =
      nameToText . TypeCheck.getName <$> maybeName

listToFnLiteral :: Monad m => EntityInfo -> DList FnLiteral -> Eval.NF -> ExceptT EvaluatorError m FnLiteral
listToFnLiteral _  acc Eval.Omitted                     = pure (FnArray (toList (DList.snoc acc FnUnknown)))
listToFnLiteral _  acc (Eval.MkNF Eval.ValNil)          = pure (FnArray (toList acc))
listToFnLiteral ei acc (Eval.MkNF (Eval.ValCons v1 v2)) = do
  l1 <- nfToFnLiteral ei v1
  listToFnLiteral ei (DList.snoc acc l1) v2
listToFnLiteral _  _acc (Eval.MkNF _)                   =
  throwError $ InterpreterError "#EVAL produced a type-incorrect list."

-- | Helper: serialized action info
data SerializedAction = SerializedAction
  { modal :: FnLiteral
  , actionPat :: FnLiteral
  }

-- | Serialize a regulative action (MUST/MAY/SHANT/DO action) to FnLiteral
serializeRAction :: RAction Resolved -> SerializedAction
serializeRAction (MkAction _ deonticModal pat _) =
  SerializedAction
    { modal = FnLitString $ case deonticModal of
        DMust    -> "MUST"
        DMay     -> "MAY"
        DMustNot -> "SHANT"
        DDo      -> "DO"
    , actionPat = FnLitString (actionText pat)
    }

-- | An action, as a JSON payload should carry it.
--
-- A bare action name is spelled as 'constructorText' spells it, without
-- backticks. That is how the @eventAction@ of the event that answers the
-- obligation is spelled, and how the README's "Answers" says an enum answer is
-- spelled, so a client can compare them. A name the rule does not declare is a
-- binder, a 'PatVar', which matches any event; it is a bare name all the same,
-- and a space in it must not change how it is spelled. An action that carries a
-- value, a string say, is rule source, and so is a pattern that is not a name at
-- all. That source is spelled as the command line spells an action
-- ('Print.printActionPattern'): a pinned name or literal bare, a pinned
-- expression in brackets, and @EXACTLY@ where the source wrote it. A pinned name
-- is a reference and not a binder, so it is spelled as the command line spells
-- it, with backticks if it has a space, which 'constructorText' does not.
-- Exported for its test.
actionText :: Pattern Resolved -> Text
actionText = \ case
  PatApp _ name [] -> constructorText name
  PatVar _ name    -> constructorText name
  pat              -> Print.docText (Print.printActionPattern pat)

-- | An obligation's party, as a JSON payload should carry it. A bare name is
-- spelled as 'constructorText' spells it, as 'actionText' spells an action, and
-- as the @eventParty@ of the event that answers the obligation is spelled; that
-- includes a bare name that is not a constructor, a @GIVEN@ the party is read
-- from say. A party expression that is more than a name, a record built
-- @WITH@ fields, is rule source.
--
-- The name is the identifier, not the party it stands for: @PARTY seller@ with
-- @seller MEANS ...@, or with @seller@ a @GIVEN@, answers @seller@ until an
-- event has been compared with it, so comparing that with an @eventParty@ is
-- still false there.
partyText :: Expr Resolved -> Text
partyText = \ case
  App _ name [] -> constructorText name
  expr          -> Print.prettyLayout expr

-- | Serialize Either RExpr (Value NF) — used for ROp operands
serializeEitherValue :: (Monad m) => EntityInfo -> Either (Expr Resolved) (Eval.Value Eval.NF) -> ExceptT EvaluatorError m FnLiteral
serializeEitherValue _  (Left expr)  = pure $ FnLitString (Print.prettyLayout expr)
serializeEitherValue ei (Right val)  = valueToFnLiteral ei val

-- | Serialize the party of an obligation: an evaluated one is a value, and an
-- unevaluated one is 'partyText'.
--
-- NOT 'serializeEitherValue', which is also how an unevaluated operand of
-- @RAND@ \/ @ROR@ is printed, and that is a whole contract, not a name.
serializeParty :: (Monad m) => EntityInfo -> Either (Expr Resolved) (Eval.Value Eval.NF) -> ExceptT EvaluatorError m FnLiteral
serializeParty _  (Left expr) = pure $ FnLitString (partyText expr)
serializeParty ei (Right val) = valueToFnLiteral ei val

-- | Serialize the deadline/due field of an obligation
serializeDue :: (Monad m) => EntityInfo -> Either (Maybe (Expr Resolved)) (Eval.Value Eval.NF) -> ExceptT EvaluatorError m FnLiteral
serializeDue _  (Left Nothing)     = pure FnUnknown
serializeDue _  (Left (Just expr)) = pure $ FnLitString (Print.prettyLayout expr)
serializeDue ei (Right val)        = valueToFnLiteral ei val

-- | Serialize a breach reason to FnLiteral.
--
-- It writes @obligatedParty@ for a missed deadline, and when the breach
-- happened: @effective@, the moment it took effect, and @observed@, the moment
-- it came to light, as @L4.Evaluate.ValueLazyJSON.reasonToJson@ does. A declared
-- breach with no instant (one evaluated outside any run, or whose hand-off clock
-- was not a number) has neither, and writes neither. The tag's key (@reason@
-- here, @type@ there), a declared breach's tag (@explicit@ against
-- @explicit_breach@) and its @BECAUSE@ (@detail@ against @reason@) still differ
-- between the two writers. The jl4-mlir runtime writes the explicit-breach
-- object too (@jl4-mlir/runtime/jl4-runtime.mjs@, 'deonticBreachToWire'),
-- without these keys.
serializeBreachReason :: (Monad m) => EntityInfo -> Eval.ReasonForBreach Eval.NF -> ExceptT EvaluatorError m FnLiteral
serializeBreachReason ei reason = case reason of
  Eval.DeadlineMissed evParty evAction evTimestamp oblParty oblAction oblDeadline _ -> do
    evPartyLit <- nfToFnLiteral ei evParty
    evActionLit <- nfToFnLiteral ei evAction
    oblPartyLit <- nfToFnLiteral ei oblParty
    let oblActionLit = serializeRAction oblAction
    pure $ FnObject $
      [ ("reason", FnLitString "deadline_missed")
      , ("eventParty", evPartyLit)
      , ("eventAction", evActionLit)
      , ("timestamp", FnLitDouble $ fromRational evTimestamp)
      , ("obligatedParty", oblPartyLit)
      , ("obligationAction", oblActionLit.actionPat)
      , ("deadline", FnLitDouble $ fromRational oblDeadline)
      ] <> timingLits
  Eval.ExplicitBreach mParty mReason _ -> do
    partyLit <- case mParty of
      Just nf -> nfToFnLiteral ei nf
      Nothing -> pure FnUnknown
    reasonLit <- case mReason of
      Just nf -> nfToFnLiteral ei nf
      Nothing -> pure FnUnknown
    pure $ FnObject $
      [ ("reason", FnLitString "explicit")
      , ("party", partyLit)
      , ("detail", reasonLit)
      ] <> timingLits
  where
    timingLits =
      [ ("effective", FnLitDouble (fromRational e)) | Just e <- [Eval.breachEffective reason] ]
      <> [ ("observed", FnLitDouble (fromRational o)) | Just o <- [Eval.breachObserved reason] ]

-- ----------------------------------------------------------------------------
-- L4 helpers
-- ----------------------------------------------------------------------------

typecheckModule :: (MonadIO m) => FilePath -> Text -> ModuleContext -> m ([Text], Maybe Rules.TypeCheckResult)
typecheckModule file input moduleContext = do
  fixedNow <- liftIO Eval.readFixedNowEnv
  evalConfig <- liftIO $ Eval.resolveEvalConfig fixedNow apiDefaultPolicy
  liftIO $ oneshotL4ActionAndErrorsIn bundleScope evalConfig file \nfp -> do
    let
      uri = normalizedFilePathToUri nfp
    -- Add all module files as virtual files for IMPORT resolution
    -- Note: embedded libraries are resolved by the import resolver's embedded
    -- tier (the only library tier 'bundleScope' leaves), which
    -- 'Shake.getVirtualFile' serves from a pure map; no need to register
    -- them as virtual files here.
    forM_ (Map.toList moduleContext) $ \(path, content) -> do
      let modulePath = toNormalizedFilePath ("./" <> path)
      _ <- Shake.addVirtualFile modulePath content
      pure ()
    -- Add the main file
    _ <- Shake.addVirtualFile nfp input
    Shake.use Rules.TypeCheck uri

-- | Evaluate a generated wrapper's module. A wrapper that answers
-- @JUST (f args)@ has the answer inside its JUST read as deep as the direct
-- path reads @f args@ ('Eval.answerInJust'), so both paths reach the same
-- depth of an answer and give the same verdict.
evaluateModule :: (MonadIO m) => AnswerShape -> FilePath -> Text -> ModuleContext -> m ([Text], Maybe [Eval.EvalDirectiveResult])
evaluateModule shape file input moduleContext = do
  fixedNow <- liftIO Eval.readFixedNowEnv
  baseConfig <- liftIO $ Eval.resolveEvalConfig fixedNow apiDefaultPolicy
  let evalConfig = baseConfig { Eval.answerInJust = shape == WrappedInJust }
  liftIO $ oneshotL4ActionAndErrorsIn bundleScope evalConfig file \nfp -> do
    let
      uri = normalizedFilePathToUri nfp
    -- Add all module files as virtual files for IMPORT resolution
    -- Note: embedded libraries are resolved by the import resolver's embedded
    -- tier (the only library tier 'bundleScope' leaves), which
    -- 'Shake.getVirtualFile' serves from a pure map; no need to register
    -- them as virtual files here.
    forM_ (Map.toList moduleContext) $ \(path, content) -> do
      let modulePath = toNormalizedFilePath ("./" <> path)
      _ <- Shake.addVirtualFile modulePath content
      pure ()
    -- Add the main file
    _ <- Shake.addVirtualFile nfp input
    -- The directive results straight from the heap, as 'Rules.EvaluateLazy'
    -- gave them before it stopped evaluating a module whose import has errors
    -- (smucclaw/l4-ide#1025). A deployed file's environment is built from the
    -- same heap ('typecheckAndEvalBundle'), and the deploy tolerates a file
    -- whose only errors are names it reads and never declares ('isOutOfScope'),
    -- imported or not, so going through 'Rules.EvaluateLazy' here would refuse
    -- on the wrapper path a call the direct path answers. The wrapper over
    -- such a file has the same errors, and is evaluated as the file is
    -- ('evaluateDeployedFile'), so that a call that reaches such a name is told
    -- so on both paths ('notInScopeAnswer').
    fmap snd <$> evaluateDeployedFile evalConfig uri

-- ----------------------------------------------------------------------------
-- L4 syntax builders
-- ----------------------------------------------------------------------------

mkNormalName :: Text -> RawName
mkNormalName = NormalName

-- ----------------------------------------------------------------------------
-- Trace builders
-- ----------------------------------------------------------------------------

buildReasoningTree :: Maybe EvalTrace -> Reasoning
buildReasoningTree Nothing  = emptyReasoning
buildReasoningTree (Just t) = traceToReasoning t

traceToReasoning :: EvalTrace -> Reasoning
traceToReasoning (Trace lbl [] val) =
  Reasoning
    { exampleCode = labelExample lbl
    , explanation = [resultLine val]
    , children = []
    }
traceToReasoning (Trace lbl [(expr, kids)] val) =
  Reasoning
    { exampleCode = labelExample lbl <> [Print.prettyLayout expr]
    , explanation = [resultLine val]
    , children = fmap traceToReasoning kids
    }
traceToReasoning (Trace lbl ((expr, kids) : rest) val) =
  traceToReasoning (Trace lbl [(expr, kids ++ [Trace lbl rest val])] val)

labelExample :: Maybe Resolved -> [Text]
labelExample = maybe [] (\resolved -> [nameToText (getOriginal resolved)])

resultLine :: Either EvalException Eval.NF -> Text
resultLine val =
  "Result: " <> case val of
    Left exc -> Text.unlines (Eval.prettyEvalException exc)
    Right v -> Print.prettyLayout v
