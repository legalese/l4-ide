{-# LANGUAGE ViewPatterns #-}
module Backend.Jl4 (createFunction, createRunFunctionFromCompiled, getFunctionDefinition, buildFunDecide, ModuleContext, CompiledModule(..), SharedModuleContext(..), precompileModule, buildSharedContext, refusingImportsOf, missingCasesOf, buildCompiledFromShared, evaluateWithCompiled, actionText, typecheckModule, buildImportEnvironment, typecheckAndEvalBundle, emptyEvalEnvironment, requiresWrapperEvaluation, isOutOfScope, UndeclaredNames, undeclaredNamesOf, notInScopeAnswer, undeclaredNameReason) where

import Base hiding (trace)
import qualified Base.DList as DList
import qualified Base.Map as Map
import qualified Base.Text as Text
import qualified Data.Time.Format.ISO8601 as ISO8601

import L4.Annotation
-- import qualified L4.Evaluate.Value as Eval
import qualified L4.Evaluate.ValueLazy as Eval
import L4.Evaluate.ReadBudget (Cut (..), cutMessage, cutOf)
import qualified L4.EvaluateLazy as Eval
import L4.EvaluateLazy.Machine (EvalException (InternalEvalException), InternalEvalException (RuntimeScopeError), emptyEnvironment, jsonForMessage, parseDateText, parseTimeText, jsonDateText, directDateText, directTimeText)
import qualified L4.Evaluate.ValueLazy as EvalEnv (Environment)
import L4.EvaluateLazy.Trace
import L4.EvaluateLazy.Machine (readDatetimeText)
import qualified L4.EvaluateLazy.GraphViz2 as GraphViz
import L4.TracePolicy (apiDefaultPolicy, TracePolicy(..))
import qualified L4.TracePolicy as TracePolicy
import L4.Names
import L4.Parser.SrcSpan (SrcRange (..))
import L4.Viz.MissingCases (MissingCases, missingCasesFrom, noMissingCases)
import L4.Print
import qualified L4.Print as Print
import L4.Syntax
import qualified L4.TypeCheck as TypeCheck
import L4.TypeCheck.Types (CheckError (OutOfScopeError), CheckErrorWithContext (..), EntityInfo, Environment, Substitution)
import L4.TypeCheck.Unify (synonymExpansionFuel)
import L4.TypeSynonym (substituteTypeParams)
import L4.Utils.Ratio
import Development.IDE.Graph (Action)
import qualified LSP.Core.Shake as Shake
import Control.Exception (evaluate, throwIO)
import EvalLimits (currentAllocationLimit)
import GHC.IO.Exception (AllocationLimitExceeded (..))
import LSP.Core.Types.Diagnostics (FileDiagnostic (..), messageOfL, prettyDiagnostic)
import qualified L4.IgnoredAnnotation as IA
import Data.Functor.Const (Const (..))
import LSP.L4.Oneshot (oneshotL4ActionAndDiagnosticsIn, oneshotL4ActionAndErrorsIn)
import qualified LSP.L4.Rules as Rules
import Optics ((^.), (%))

import Language.LSP.Protocol.Types (Diagnostic (..), DiagnosticSeverity (..), normalizedFilePathToUri, toNormalizedFilePath)
import System.FilePath ((<.>), takeExtension, takeFileName)
import Data.Char (isSpace)
import qualified Data.Map.Strict as StrictMap
import qualified Data.Set as Set
import qualified L4.API.EmbeddedLibraries as EmbeddedLibraries

import L4.Refusal (AlwaysRefusing, PlanDecline, alwaysRefusingGiven, planDecline)

import Backend.Api
import Backend.CodeGen (generateEvalWrapper, GeneratedCode(..), AnswerShape(..), RequiredInput(..))
import Backend.MaybeLift (stringConversionFn)
import L4.Export (AssumeRewrite(..), extractAssumeParamResolveds, rewriteModuleAssumes)
import L4.Export.Shape (recordLikeConstructor)
import L4.Discharge (Binder (..), sectionBinders)
import L4.Presumption
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Aeson
import qualified Data.Scientific as Scientific
import qualified Data.Time as Time
import qualified Data.Vector as Vector
import Data.Either (lefts, rights)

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
  , compiledSubstitution :: !Substitution            -- ^ What the checker worked out for the types it had left
                                                     -- open. The types recorded in 'compiledModule' still name
                                                     -- those by number, so a reader of them needs this: without
                                                     -- it a @BRANCH@ with a @REFUSE@ among its answers is not
                                                     -- seen to be BOOLEAN, and the ladder draws it as one box.
                                                     -- It is the entry module's own, and no import's.
  , compiledDecide :: !(Decide Resolved)
  , compiledImportEnv :: !EvalEnv.Environment        -- ^ Evaluator environment from imports
  , compiledAllDeclares :: ![Declare Resolved]       -- ^ DECLAREs from the entry file AND every transitively-imported file.
                                                     -- Consulted by 'buildModuleInfo' so a record parameter
                                                     -- whose type is defined in an IMPORT'd file resolves —
                                                     -- the entry module's own 'flattenDeclares' wouldn't see it.
  , compiledUndeclared :: !UndeclaredNames           -- ^ The entry file and the files it imports that read names they
                                                     -- never declare, which the deploy tolerates ('isOutOfScope'),
                                                     -- so that a call that reaches one is told so ('notInScopeAnswer').
  , compiledDecline :: !(Maybe PlanDecline)          -- ^ Why the function's rule may refuse ('L4.Refusal.planDecline'),
                                                     -- worked out once, when it is compiled, from the entry module and
                                                     -- every module it imports. Only this result is kept: keeping the
                                                     -- modules would keep every import's check result alive.
  , compiledRefusingImports :: !AlwaysRefusing       -- ^ The definitions of the imported modules that always refuse
                                                     -- ('refusingImportsOf'), the prelude's @TBD@ among them, with the
                                                     -- reason of each: the ladder marks a reference to one as a box that
                                                     -- is not a question. One map for the file, shared by its functions.
  , compiledMissingCases :: !MissingCases            -- ^ The cases the checker found missing from the CONSIDERs of the
                                                     -- entry module: the ladder draws each as a box that is not a
                                                     -- question, where it would say FALSE and evaluation stops. Shared,
                                                     -- as the one above is. Nothing is stored: a deployment is compiled
                                                     -- again from its source when the service starts.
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
  , sharedSubstitution :: !Substitution
    -- ^ Of the entry module ('CompiledModule.compiledSubstitution').
  , sharedModuleContext :: !ModuleContext
  , sharedImportEnv :: !EvalEnv.Environment
  , sharedSource :: !Text
  , sharedAllDeclares :: ![Declare Resolved]
    -- ^ DECLAREs from the entry file + every transitively-imported
    --   file. Carried through into 'CompiledModule.compiledAllDeclares'
    --   so direct-AST evaluation can resolve cross-file record types.
  , sharedUndeclared :: !UndeclaredNames
    -- ^ The entry file and the files it imports that read names they never
    --   declare ('undeclaredNamesOf').
  , sharedDeclineOf :: !(Decide Resolved -> Maybe PlanDecline)
    -- ^ 'planDecline' of the entry module and every module it imports, directly
    --   or not, applied once for the file: the index of every top-level
    --   definition that it builds is shared by every function compiled from
    --   the file, and is not built again for each. Read only while each
    --   function is compiled, for 'CompiledModule.compiledDecline'; the shared
    --   context is not kept after compilation, and with it goes the index.
  , sharedRefusingImports :: !AlwaysRefusing
    -- ^ 'CompiledModule.compiledRefusingImports'.
  , sharedMissingCases :: !MissingCases
    -- ^ 'CompiledModule.compiledMissingCases'.
  }

-- | The definitions of these modules, the ones a file imports, directly or not, that
-- always refuse. Worked out in full, so that it does not keep the modules.
refusingImportsOf :: [Module Resolved] -> AlwaysRefusing
refusingImportsOf = force . alwaysRefusingGiven Map.empty

-- | The cases the checker found missing from the CONSIDERs of the module it checked.
-- Worked out in full, so that it does not keep the check's other findings.
missingCasesOf :: Rules.TypeCheckResult -> MissingCases
missingCasesOf tcRes = force (missingCasesFrom tcRes.infos)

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
  -> Substitution
  -> IO SharedModuleContext
buildSharedContext filepath source moduleContext resolvedModule dependencies env entityInfo substitution = do
  importEnv <- buildImportEnvironment filepath source moduleContext entityInfo
  pure SharedModuleContext
    { sharedModule = resolvedModule
    , sharedEnvironment = env
    , sharedEntityInfo = entityInfo
    , sharedSubstitution = substitution
    , sharedModuleContext = moduleContext
    , sharedImportEnv = importEnv
    , sharedSource = source
    -- Fallback path (single-file compile, no bundle info): the best we
    -- can do is the entry module's own DECLAREs. The bundle-compile
    -- path in Compiler.hs overrides this with the full cross-file set
    -- via 'buildSharedContextWithDeclares'.
    , sharedAllDeclares = moduleDeclaresOnly resolvedModule
    -- This path has not the check's errors either; the bundle-compile path
    -- in Compiler.hs gives them ('undeclaredNamesOf').
    , sharedUndeclared = Map.empty
    , sharedDeclineOf = planDecline (resolvedModule : dependencies)
    , sharedRefusingImports = refusingImportsOf dependencies
    -- This path has not the check's warnings; the bundle-compile path in
    -- Compiler.hs gives them.
    , sharedMissingCases = noMissingCases
    }

-- | Build a CompiledModule for a single function, reusing shared context.
-- Only extracts the function-specific Decide; everything else is shared.
buildCompiledFromShared :: SharedModuleContext -> RawName -> IO (Either Text CompiledModule)
buildCompiledFromShared shared funName = runExceptT $ do
  decide <- withExceptT evalErrorToText $ getFunctionDefinition funName shared.sharedModule
  decline <- liftIO $ evaluate $ force $ shared.sharedDeclineOf decide
  pure CompiledModule
    { compiledModule = shared.sharedModule
    , compiledEnvironment = shared.sharedEnvironment
    , compiledEntityInfo = shared.sharedEntityInfo
    , compiledSubstitution = shared.sharedSubstitution
    , compiledDecide = decide
    , compiledImportEnv = shared.sharedImportEnv
    , compiledAllDeclares = shared.sharedAllDeclares
    , compiledUndeclared = shared.sharedUndeclared
    , compiledDecline = decline
    , compiledRefusingImports = shared.sharedRefusingImports
    , compiledMissingCases = shared.sharedMissingCases
    }
 where
  evalErrorToText :: EvaluatorError -> Text
  evalErrorToText (InterpreterError t) = t
  evalErrorToText (EvaluatorRefused reason _) = "The model refuses to answer: " <> reason
  evalErrorToText (EvaluatorLimited _ msg) = msg
  evalErrorToText (RequiredParameterMissing pm) = "Required parameter missing: expected " <> Text.textShow pm.expected <> ", got " <> Text.textShow pm.actual
  evalErrorToText (UnknownArguments args) = "Unknown arguments: " <> Text.intercalate ", " args
  evalErrorToText (CannotHandleParameterType lit) = "Cannot handle parameter type: " <> jsonForMessage (Aeson.toJSON lit)
  evalErrorToText CannotHandleUnknownVars = "Cannot handle unknown variables"

-- | Where the 'IMPORT's of a deployed bundle may be resolved: the bundle's own
-- files (the VFS tier, consulted first), then the standard library built into
-- this binary, and nothing from the host. The service serves bundles that
-- somebody else uploaded, to callers who cannot see the machine it runs on, so
-- a `prelude.l4` in the working directory or a `JL4_LIBRARY_PATH` in the
-- environment must not be able to replace the stdlib for every deployment —
-- it did, silently (a deploy "applied", every call answered 422 `sum is not
-- in scope`, nothing was logged). Every session the service opens uses this.
--
-- Ruled 2026-10-12 (bench "Main Wave Rulings", card R5, option A); one of its
-- conditions is that an IMPORT that resolves to nothing is logged when a bundle
-- is compiled, on a deploy or on a restart ('typecheckAndEvalBundle' returns
-- them). See specs/todo/LIBRARY-RESOLUTION-SHADOW-SPEC.md §10.
bundleScope :: Rules.LibraryScope
bundleScope = Rules.EmbeddedStdlibOnly

-- | Typecheck and evaluate all files in a bundle in a SINGLE Shake session.
-- This avoids creating N independent IDE sessions that redundantly re-parse
-- and re-typecheck overlapping imports. Shake caches intermediate results
-- (parse, import resolution, typecheck) and shares them across all files.
--
-- Returns per-file typecheck results and per-file evaluator environments
-- (for files that have exports and need import environments), the IMPORTs
-- of the bundle's @.l4@ files that resolved to nothing, as (importing file,
-- module name), and the annotation lines this version of L4 ignored. The caller
-- says so of an unresolved IMPORT in its log: the diagnostic for one is in the
-- session's store, which this function does not hand back, and a bundle with an
-- unresolvable IMPORT still compiles. Whether an ignored annotation refuses a
-- deployment is "Compiler".compileBundle's rule; 'L4.IgnoredAnnotation' says why
-- the lexer lets one through.
typecheckAndEvalBundle
  :: Bool
  -- ^ Whether an IMPORT below a § heading is let through
  -- ('Eval.allowImportsUnderHeadings'): 'True' when a deployment stored by an
  -- earlier build is restored, 'False' for a new deploy, which it refuses.
  -> ModuleContext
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
        , [(FilePath, IA.IgnoredAnnotation)]
        -- ^ Annotation lines this version of L4 ignored (an unknown name, or
        -- a known one without the form it needs), with the bundle file each
        -- is in. Which of them refuse a deployment is the caller's rule.
        )
typecheckAndEvalBundle allowUnderHeadings moduleContext evalFiles = do
  fixedNow <- Eval.readFixedNowEnv
  baseConfig <- Eval.skipLedgerDisplay <$> Eval.resolveEvalConfig fixedNow apiDefaultPolicy
  let evalConfig = baseConfig { Eval.allowImportsUnderHeadings = allowUnderHeadings }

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
    [] -> pure ([], StrictMap.empty, StrictMap.empty, [], [])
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
          ignored =
            [ (path, a)
            | d@FileDiagnostic{fdFilePath = uri} <- diags
            , Just a <- [getConst (messageOfL @IA.IgnoredAnnotation Const d)]
            , Just path <- [StrictMap.lookup uri uriToPath]
            ]
      pure (errs, tcMap, evalMap, unresolved, ignored)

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
    , compiledSubstitution = tcRes.substitution
    , compiledDecide = decide
    , compiledImportEnv = importEnv
    , compiledAllDeclares = moduleDeclaresOnly tcRes.module'
    -- Which of the file's IMPORTs resolve to nothing is not known here: only
    -- the bundle's session tells ('typecheckAndEvalBundle').
    , compiledUndeclared = undeclaredNamesOf moduleContext [] tcRes
    , compiledDecline = decline
    , compiledRefusingImports = refusingImportsOf (map (.module') (Rules.transitiveDependencies tcRes))
    , compiledMissingCases = missingCasesOf tcRes
    }
 where
  evalErrorToText :: EvaluatorError -> Text
  evalErrorToText (InterpreterError t) = t
  evalErrorToText (EvaluatorRefused reason _) = "The model refuses to answer: " <> reason
  evalErrorToText (EvaluatorLimited _ msg) = msg
  evalErrorToText (RequiredParameterMissing pm) = "Required parameter missing: expected " <> Text.textShow pm.expected <> ", got " <> Text.textShow pm.actual
  evalErrorToText (UnknownArguments args) = "Unknown arguments: " <> Text.intercalate ", " args
  evalErrorToText (CannotHandleParameterType lit) = "Cannot handle parameter type: " <> jsonForMessage (Aeson.toJSON lit)
  evalErrorToText CannotHandleUnknownVars = "Cannot handle unknown variables"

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

-- | Cache of record / enum type information gathered once from the
-- typechecked 'Module Resolved'. Used by 'fnLiteralToExprTyped' to
-- convert 'FnObject' into @App recordCtorRef [fieldExpr,...]@ (in
-- declaration order) and 'FnLitString' into an enum constructor ref
-- when the expected type is an enum.
data ModuleInfo = ModuleInfo
  { miRecords      :: Map Unique (Resolved, [(Text, Type' Resolved, Maybe (Expr Resolved))])
    -- ^ record type unique -> (type-constructor ref, [(field name, field type, its TYPICALLY)])
  , miEnumVariants :: Map Unique [(Text, Resolved)]
    -- ^ enum type unique -> [(variant name, variant constructor ref)]
  , miSynonyms     :: Map Unique ([Unique], Type' Resolved)
    -- ^ synonym type unique -> (its parameters, its body)
  , miTagged       :: Map Unique (Text, [(Text, Resolved, [(Text, Type' Resolved)])])
    -- ^ for an enum type with a constructor that carries fields: the type's
    -- name, and each constructor's name, ref and fields (none for one that
    -- carries none), in declaration order
  , miParams       :: Map Unique [Unique]
    -- ^ record or enum type unique -> the parameters it declares, which its
    -- fields' types above still name: 'lookupRecord' and 'lookupTagged' put in
    -- what a type gives for them
  }

-- | Flatten a module's own top-level + nested DECLAREs. Does not
-- follow IMPORTs — use 'compiledAllDeclares' (populated at bundle
-- compile time) when cross-file types need to resolve.
moduleDeclaresOnly :: Module Resolved -> [Declare Resolved]
moduleDeclaresOnly (MkModule _ _ section) = flattenDeclares section
  where
    flattenDeclares :: Section Resolved -> [Declare Resolved]
    flattenDeclares (MkSection _ _ _ _ decls) = concatMap step decls
      where
        step (Declare _ d)  = [d]
        step (Section _ s') = flattenDeclares s'
        step _              = []

buildModuleInfo :: [Declare Resolved] -> ModuleInfo
buildModuleInfo decls = ModuleInfo
  { miRecords      = Map.fromList [ r | Just r <- map recordFor decls ]
  , miEnumVariants = Map.fromList [ r | Just r <- map enumFor   decls ]
  , miSynonyms     = Map.fromList
      [ (getUnique tyName, (map getUnique params, body))
      | MkDeclare _ _ (MkAppForm _ tyName params _) (SynonymDecl _ body) <- decls ]
  , miTagged       = Map.fromList
      [ (getUnique tyName, (rawNameToText (rawName (getActual tyName)), map conOf ctors))
      | MkDeclare _ _ (MkAppForm _ tyName _ _) decl@(EnumDecl _ ctors) <- decls
      , not (recordLike tyName decl)
      , any (\(MkConDecl _ _ fs) -> not (null fs)) ctors
      ]
  , miParams       = Map.fromList
      [ (getUnique tyName, map getUnique params)
      | MkDeclare _ _ (MkAppForm _ tyName params@(_ : _) _) _ <- decls ]
  }
  where
    -- One constructor, named like the type, that carries fields: a record, as
    -- JSONDECODE and the schemas read it ('recordLikeConstructor'), so it is
    -- among the records, and neither tagged nor an enum.
    recordLike tyName decl = isJust (recordLikeConstructor (rawNameToText (rawName (getActual tyName))) decl)

    conOf (MkConDecl _ c fs) =
      ( rawNameToText (rawName (getActual c))
      , c
      , [ (rawNameToText (rawName (getActual fn)), fty) | MkTypedName _ fn fty _ _ <- fs ]
      )

    recordFor :: Declare Resolved -> Maybe (Unique, (Resolved, [(Text, Type' Resolved, Maybe (Expr Resolved))]))
    -- A 'RecordDecl' carries its value-level constructor in the 'Maybe n'
    -- slot — *not* the type name in the outer 'AppForm'. The evaluator
    -- binds the record builder under that constructor's unique in
    -- 'evalConDecl', so we key our cache off the type name but build the
    -- 'App' using the constructor Resolved.
    recordFor (MkDeclare _ _ (MkAppForm _ tyName _ _) (RecordDecl _ (Just ctor) fields)) =
      Just (getUnique tyName, (ctor, map fieldOf fields))
    recordFor (MkDeclare _ _ (MkAppForm _ tyName _ _) decl@EnumDecl {})
      | Just (ctor, fields) <- recordLikeConstructor (rawNameToText (rawName (getActual tyName))) decl =
          Just (getUnique tyName, (ctor, map fieldOf fields))
    recordFor _ = Nothing

    -- A field, with its TYPICALLY: a field left out takes it while presumption
    -- is soft (T1b).
    fieldOf (MkTypedName _ fn fty mTypically _) = (rawNameToText (rawName (getActual fn)), fty, mTypically)

    enumFor :: Declare Resolved -> Maybe (Unique, [(Text, Resolved)])
    enumFor (MkDeclare _ _ (MkAppForm _ tyName _ _) decl@(EnumDecl _ ctors))
      | not (recordLike tyName decl) =
          Just (getUnique tyName, map ctorOf ctors)
      where
        ctorOf (MkConDecl _ c _) = (rawNameToText (rawName (getActual c)), c)
    enumFor _ = Nothing

-- | Is this @TyApp@ the built-in MAYBE / LIST type?
stripMaybe :: Type' Resolved -> Maybe (Type' Resolved)
stripMaybe (TyApp _ name [inner]) | getUnique name == TypeCheck.maybeUnique = Just inner
stripMaybe _ = Nothing

stripList :: Type' Resolved -> Maybe (Type' Resolved)
stripList (TyApp _ name [inner]) | getUnique name == TypeCheck.listUnique = Just inner
stripList _ = Nothing

stripEither :: Type' Resolved -> Maybe (Type' Resolved, Type' Resolved)
stripEither (TyApp _ name [l, r]) | getUnique name == TypeCheck.eitherUnique = Just (l, r)
stripEither _ = Nothing

-- | A type with its synonyms expanded at the head, so that a synonym for MAYBE
-- is a MAYBE when deciding what a missing or @null@ value means (T3), and a
-- synonym for a record or an enum is found. A synonym that takes parameters is
-- expanded when every parameter is given. The JSON decoder does the same
-- ('L4.EvaluateLazy.Machine.expandTypeSynonyms').
expandSyn :: ModuleInfo -> Type' Resolved -> Type' Resolved
expandSyn mi = go synonymExpansionFuel
  where
    go 0 ty = ty
    go n ty@(TyApp _ name args)
      | Just (params, body) <- Map.lookup (getUnique name) mi.miSynonyms
      , length params == length args =
          go (n - 1) (substituteTypeParams (Map.fromList (zip params args)) body)
      | otherwise = ty
    go _ ty = ty

-- | A field's type, as it is declared in a type, with what the type is given
-- put in place of its parameters: @content IS AN a@ of a @Sealed OF DATE@ is a
-- DATE. JSONDECODE reads such a field so too
-- ('L4.EvaluateLazy.Machine.instantiate').
instantiateField :: ModuleInfo -> Resolved -> [Type' Resolved] -> Type' Resolved -> Type' Resolved
instantiateField mi name args = case Map.lookup (getUnique name) mi.miParams of
  Just params | length params == length args -> substituteTypeParams (Map.fromList (zip params args))
  _ -> id

-- | An enumeration's cases, by the type's unique.
lookupEnum :: ModuleInfo -> Type' Resolved -> Maybe [(Text, Resolved)]
lookupEnum mi (TyApp _ name _) = Map.lookup (getUnique name) mi.miEnumVariants
lookupEnum _ _                 = Nothing

-- | A type with a constructor that carries fields: its name, and each
-- constructor's name, ref and fields, each field with the type it has in this
-- type ('instantiateField').
lookupTagged :: ModuleInfo -> Type' Resolved -> Maybe (Text, [(Text, Resolved, [(Text, Type' Resolved)])])
lookupTagged mi (TyApp _ name args) =
  fmap (map \(c, ref, fields) -> (c, ref, map (fmap (instantiateField mi name args)) fields))
    <$> Map.lookup (getUnique name) mi.miTagged
lookupTagged _ _                 = Nothing

-- | A record: its constructor and its fields (each with its TYPICALLY), each
-- field with the type it has in this type ('instantiateField').
lookupRecord :: ModuleInfo -> Type' Resolved -> Maybe (Resolved, [(Text, Type' Resolved, Maybe (Expr Resolved))])
lookupRecord mi (TyApp _ name args) =
  fmap (map \(field, ty, typically) -> (field, instantiateField mi name args ty, typically))
    <$> Map.lookup (getUnique name) mi.miRecords
lookupRecord _ _                 = Nothing

-- | A @TYPICALLY@ default the direct path filled at the root, for an input
-- (or a record field inside one) the request left out (W3, T1b). It becomes a
-- 0-ary definition added to the module, and the input refers to it, so that
-- the evaluator reports the default when, and only when, it is forced (T6;
-- 'L4.EvaluateLazy.RootFills').
data RootFill = RootFill
  { fillRef      :: Resolved
  , fillBody     :: Expr Resolved
  , fillPresumed :: Eval.Presumed
  }

-- | Converting a request's values to AST, collecting the root fills it made.
-- The 'Int' numbers the fills, so that each gets its own 'Unique'.
type Fills = StateT (Int, [RootFill]) (Either Text)

fillError :: Text -> Fills a
fillError = lift . Left

-- | Where fills are minted, and whether they may be (T4).
data FillCtx = FillCtx
  { fcSoft :: Bool
  , fcUri  :: NormalizedUri
  }

-- | Fill a default at the root: a fresh 0-ary definition holding it, which
-- the input refers to.
rootFill :: FillCtx -> [Text] -> Expr Resolved -> Fills (Expr Resolved)
rootFill ctx path d = do
  (i, fills) <- get
  let -- Sort char @'p'@: no other minter uses it (see the list in
      -- 'L4.Discharge.dischargeModule'), so a fill cannot collide with a name
      -- the module already has.
      ref = Def (MkUnique 'p' i ctx.fcUri)
              (MkName emptyAnno (NormalName ("presumed " <> Eval.renderPresumedPath path)))
      fill = RootFill
        { fillRef = ref
        , fillBody = d
        , fillPresumed = Eval.MkPresumed
            { Eval.path = path
            , Eval.declaredAt = rangeOf d
            , Eval.origin = Eval.FromRootFill
            , Eval.valueText = Nothing
            }
        }
  put (i + 1, fill : fills)
  pure (App emptyAnno ref [])

-- | What a request said about one input ('L4.Presumption.Supplied'): nothing
-- (the key is absent), @null@, or a value. Absent and @null@ differ: absent
-- may take a default, and @null@ never does (T3). The request map keeps the
-- difference from the wire: @"x": null@ is a key with no value.
suppliedIn :: Map Text (Maybe FnLiteral) -> Text -> Supplied FnLiteral
suppliedIn m name = case Map.lookup name m of
  Nothing       -> Absent
  Just Nothing  -> SuppliedNull "null"
  Just (Just v) -> suppliedValue v

-- | A value inside a request: @null@ and @{}@ are "not known" (T3).
suppliedValue :: FnLiteral -> Supplied FnLiteral
suppliedValue = \case
  FnUnknown   -> SuppliedNull "null"
  FnUncertain -> SuppliedNull "{}"
  v           -> Supplied v

-- | Convert one top-level input of the request, filling its default if it is
-- absent, has one, and presumption is soft. The decision is
-- 'L4.Presumption.fillDecision', the one the JSON decoder takes; this path
-- carries it out with root fills instead of a decoded record. Messages lead
-- with @label@ (\"Parameter 'x'\").
rootInputExpr
  :: ModuleInfo
  -> FillCtx
  -> Map Text (Expr Resolved)   -- ^ the defaults a request may leave an input out for
  -> Text                       -- ^ how a message names the input
  -> Text
  -> Type' Resolved
  -> Supplied FnLiteral
  -> Fills (Expr Resolved)
rootInputExpr mi ctx defaults label name ty0 supplied =
  case fillDecision ctx.fcSoft (isJust (stripMaybe ty)) (Map.lookup name defaults) supplied of
    UseDefault d                   -> rootFill ctx [name] d
    -- D7.3's NOTHING for a MAYBE input left out is a presumption too (T1b
    -- puts it under the switch), so it is filled, and reported, the same way.
    UseNothing                     -> rootFill ctx [name] nothingExpr
    NullIsNothing                  -> pure nothingExpr
    RefuseMissing why              -> fillError (label <> ": missing required parameter" <> withheldText why)
    RefuseNull spelling hasDefault -> fillError (label <> " " <> nullRefusalText spelling hasDefault)
    UseValue                       -> case supplied of
      Supplied v -> withPrefix (label <> ": ") (fnLiteralToExprTyped mi ctx [name] ty (Just v))
      _          -> fillError (label <> ": missing required parameter")
  where
    ty = expandSyn mi ty0

-- | Prefix a conversion's failure.
withPrefix :: Text -> Fills a -> Fills a
withPrefix prefix act = StateT \ st -> either (Left . (prefix <>)) Right (runStateT act st)

nothingExpr :: Expr Resolved
nothingExpr = App emptyAnno TypeCheck.nothingRef []

-- | Run a conversion, keeping its failure as a value, so that every input's
-- failure can be reported together rather than only the first.
attempt :: Fills a -> Fills (Either Text a)
attempt act = StateT \ st -> case runStateT act st of
  Left err       -> Right (Left err, st)
  Right (a, st') -> Right (Right a, st')

-- | Convert an 'FnLiteral' (possibly missing) to an L4 AST expression
-- that matches the expected 'Type' Resolved'. Handles MAYBE wrapping /
-- unwrapping, record construction (via declaration-order field lookup),
-- enum constructor coercion from 'FnLitString', and nested lists /
-- records. Fails for cases that can't be represented as a pure
-- AST value ('FnUnknown' / 'FnUncertain' against a non-MAYBE type); such a
-- failure is a refusal, not a fallback. With 'requiresWrapperEvaluation' in
-- front, a request holding either value does not get here.
--
-- A record field the value leaves out takes its @DECLARE@'s @TYPICALLY@ while
-- presumption is soft (T1b), as a root fill named by its path.
fnLiteralToExprTyped
  :: ModuleInfo
  -> FillCtx
  -> [Text]          -- ^ the path to this value, from the request's argument
  -> Type' Resolved
  -> Maybe FnLiteral
  -> Fills (Expr Resolved)
fnLiteralToExprTyped mi ctx path ty0 mVal
  -- MAYBE type: map missing / null / explicit NOTHING literal to NOTHING,
  -- anything else to JUST <recurse with inner type>.
  | Just inner <- stripMaybe ty =
      case mVal of
        Nothing                  -> pure (App emptyAnno TypeCheck.nothingRef [])
        Just FnUnknown           -> pure (App emptyAnno TypeCheck.nothingRef [])
        Just (FnLitString "NOTHING") ->
          pure (App emptyAnno TypeCheck.nothingRef [])
        Just v -> do
          e <- fnLiteralToExprTyped mi ctx path inner (Just v)
          pure (App emptyAnno TypeCheck.justRef [e])
  | otherwise = case mVal of
      Nothing          -> fillError "missing required parameter"
      Just FnUnknown   -> fillError "unknown value for a non-MAYBE parameter"
      Just FnUncertain -> fillError "uncertain value is not supported in direct evaluation"
      Just v           -> nonMaybeValue mi ctx path ty v
  where
    ty = expandSyn mi ty0

nonMaybeValue
  :: ModuleInfo
  -> FillCtx
  -> [Text]
  -> Type' Resolved
  -> FnLiteral
  -> Fills (Expr Resolved)
nonMaybeValue mi ctx path ty
  -- An EITHER is read only as the schema publishes it, {"LEFT": [v]} or
  -- {"RIGHT": [v]} (the wire-form bench, card J3, option B). A bare value, or
  -- an object with both keys or neither, is refused: read without its side,
  -- it reached the rule as a value its type does not allow (review of #779,
  -- 2026-11-17).
  | Just (leftTy, rightTy) <- stripEither ty = \case
      FnObject [("LEFT", FnArray [v])] -> side TypeCheck.leftRef leftTy v
      FnObject [("RIGHT", FnArray [v])] -> side TypeCheck.rightRef rightTy v
      FnUnknown -> fillError "unknown value for a non-MAYBE parameter"
      FnUncertain -> fillError "uncertain value is not supported in direct evaluation"
      _ -> fillError eitherFormMessage
  | otherwise = nonEitherValue mi ctx path ty
  where
    side ref sideTy v = do
      e <- fnLiteralToExprTyped mi ctx path sideTy (Just v)
      pure (App emptyAnno ref [e])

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
            [ e | (fname, fty, _) <- decl, Just v <- [lookup fname fields], Just e <- [wireFormError mi fty v] ]
        _ -> Just (recordFormMessage ty [ (fname, fty) | (fname, fty, _) <- decl ])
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
-- a STRING a string, and a DATE, a TIME or a DATETIME a string that the
-- direct path's readers read ('directDateText', 'directTimeText', and for a
-- DATETIME the reader TODATETIME reads with, 'readDatetimeText', so far as the
-- document's zone does not decide it). The direct path passed anything else to the rule as
-- it stood, so "TRUE" for a BOOLEAN stopped on an internal type error, 5 for
-- a STRING was answered 5, and a number for a DATE was answered as that
-- number (assumed, not ruled; review of #779, 2026-11-21). Anything
-- JSONDECODE reads is let through, so the two paths read the same values,
-- and so are the forms only the direct path reads, which the wrapper then
-- refuses: a DATE with a time after it, and a TIME followed by Z, an offset
-- or a zone's name. A DATETIME is read the same way on both paths since card
-- Z1b: with no zone, or with a zone's name after a space, the wrapper path
-- reads it too.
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
      temporal "DATE" "\"2026-01-31\"" (isJust . directDateText)
  | isTypeUnique TypeCheck.timeUnique ty =
      temporal "TIME" "\"14:30:00\" or \"14:30\"" (isJust . directTimeText)
  | isTypeUnique TypeCheck.datetimeUnique ty =
      datetimeFormError val
  | otherwise = Nothing
  where
    -- a string that does not parse is quoted, in the words the wrapper used
    -- when TODATE could not read one ('wrapperDeclined')
    temporal name example parses = case val of
      FnLitString s
        | parses s -> Nothing
        | otherwise -> Just ("could not read " <> Text.textShow s <> " as a " <> name <> ", a string such as " <> example)
      _ -> Just ("a " <> name <> " is a string such as " <> example)

-- | A DATETIME the check before routing refuses ('scalarFormError'): a text
-- that no document's zone would read, a form no row of the table reads. One
-- the reader refuses for a reason it names, an abbreviation such as CST, an
-- offset that is not the zone's, a local time a named zone skips (after a
-- space, or in brackets with no offset), is refused with that reason, as
-- JSONDECODE gave it on unstable for a record's field (review of the sync of
-- main, 2026-12-05); one of which no part reads, such as "garbage", with an
-- example. A refusal that depends on the document's zone (a time with no zone
-- that its zone skips or has twice or has after 2037, a document zone the
-- program does not list) is not made here, which cannot see the document's
-- zone: the evaluator makes it, when the input is read, in the reader's own
-- words (decided by Claude 2026-12-05, pending Meng's review).
datetimeFormError :: FnLiteral -> Maybe Text
datetimeFormError = \case
  FnLitString s -> case readDatetimeText s of
    Right _ -> Nothing
    Left refusal -> Just $ "could not read " <> Text.textShow s <> " as a DATETIME" <>
      case Text.stripPrefix ("Could not parse datetime string '" <> s <> "': ") refusal of
        Just why -> ": " <> why
        Nothing -> ", a string such as " <> example
  _ -> Just ("a DATETIME is a string such as " <> example)
 where
  example = "\"2026-01-31T14:30:00Z\""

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
  -> FillCtx
  -> [Text]
  -> Type' Resolved
  -> FnLiteral
  -> Fills (Expr Resolved)
nonEitherValue mi ctx path ty = \case
  FnLitInt i     -> pure (Lit emptyAnno (NumericLit emptyAnno (fromIntegral i)))
  FnLitDouble d  -> pure (Lit emptyAnno (NumericLit emptyAnno
                            (toRational (Scientific.fromFloatDigits d))))
  FnLitBool True  -> pure (App emptyAnno TypeCheck.trueRef [])
  FnLitBool False -> pure (App emptyAnno TypeCheck.falseRef [])
  FnLitString s
    -- A constructor that carries fields is not its bare name (card J1, option A).
    | Just (_, ctors) <- lookupTagged mi ty, Just (_, _, _ : _) <- findCtor s ctors ->
        fillError (bareConstructorMessage s)
    -- If the expected type is an enum, resolve the string to a variant.
    | Just variants <- lookupEnum mi ty ->
        case lookup s variants of
          Just ref -> pure (App emptyAnno ref [])
          Nothing  -> fillError ("unknown enum variant: " <> s)
    -- Date / time / datetime strings against a temporal parameter.
    -- The wire format mirrors JSON Schema ('date', 'time', 'date-time'
    -- formats); parse here and emit the primitive constructor so the
    -- evaluator sees a real temporal value instead of a rejected
    -- STRING literal.
    --
    -- A DATE, a TIME and a DATETIME are read as the check before routing
    -- reads them ('scalarFormError'), a DATE and a TIME by readers that read
    -- what JSONDECODE reads and more ('directDateText', 'directTimeText') and
    -- a DATETIME by the evaluator's reader (DATETIME_FROM_TEXT), so the direct
    -- path reads the same values as the wrapper wherever both read a string:
    -- "31/01/2026" was a STRING here and a DATE there, and "10:30:15.5" lost
    -- its half second (assumed, not ruled; review of #779, 2026-11-21). This
    -- path's parsers of its own are gone.
    | isTypeUnique TypeCheck.dateUnique ty, Just day <- directDateText s ->
        let (y, m, d) = Time.toGregorian day
        in pure (App emptyAnno TypeCheck.dateFromDMYRef
                    [numLit d, numLit m, Lit emptyAnno (NumericLit emptyAnno (fromInteger y))])
    | isTypeUnique TypeCheck.timeUnique ty, Just tod <- directTimeText s ->
        pure $ if Time.todSec tod < 60
          then App emptyAnno TypeCheck.timeFromHMSRef
                 [ numLit (Time.todHour tod), numLit (Time.todMin tod)
                 , Lit emptyAnno (NumericLit emptyAnno (toRational (Time.todSec tod))) ]
          -- "23:59:60" is one whole day, which TIME_FROM_HMS refuses
          else App emptyAnno (Def TypeCheck.timeFromSerialUnique TypeCheck.timeFromSerialName)
                 [Lit emptyAnno (NumericLit emptyAnno (toRational (Time.timeOfDayToTime tod) / 86400))]
    -- A DATETIME is read by the evaluator, as TODATETIME and JSONDECODE read
    -- it: DATETIME_FROM_TEXT is handed the text itself, so it is the instant
    -- the text names, and the zone the text names or the document's, which
    -- this path cannot know when it builds the expression. It used to rebuild
    -- the local time through DATETIME_FROM_DTZ in UTC, which read a time with
    -- no zone, and a "Z" or an offset, on the UTC clock, and read the later of
    -- the two instants of a local time the zone has twice (decided by Claude
    -- 2026-12-05, pending Meng's review; the smallest way to give the
    -- evaluator the text, since TODATETIME gives NOTHING and no reason, and
    -- JSONDECODE needs the type the type checker puts on its node).
    | isTypeUnique TypeCheck.datetimeUnique ty, Right _ <- readDatetimeText s ->
        pure (App emptyAnno TypeCheck.datetimeFromTextRef [Lit emptyAnno (StringLit emptyAnno s)])
    -- Otherwise treat as a plain STRING literal.
    | otherwise -> pure (Lit emptyAnno (StringLit emptyAnno s))
  FnArray xs ->
    case stripList ty of
      Just elemTy ->
        List emptyAnno <$> traverse
          (\ (i, v) -> fnLiteralToExprTyped mi ctx (path <> ["[" <> Text.textShow i <> "]"]) elemTy (Just v))
          (zip [0 :: Int ..] xs)
      Nothing     -> fillError "FnArray but expected type is not LIST"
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
                  fnLiteralToExprTyped mi ctx (path <> [k, fname]) fty (Map.lookup fname innerMap)
                pure (App emptyAnno ref argExprs)
          _ -> fillError (taggedFormMessage tagged)
    | Just (ctorRef, decl) <- lookupRecord mi ty -> do
        -- Walk the record's fields in declaration order and pick each
        -- value from the supplied FnObject, by the same decision the JSON
        -- decoder takes for a field ('L4.Presumption.fillDecision'): a field
        -- left out takes its TYPICALLY, or a MAYBE NOTHING, while presumption
        -- is soft (T1b); one that nothing fills is refused, by its path.
        let fieldMap = Map.fromList fields
            decided =
              [ (fname, fty, fieldPath, fillDecision ctx.fcSoft (isJust (stripMaybe fty)) mDefault given)
              | (fname, fty0, mDefault) <- decl
              , let fieldPath = path <> [fname]
                    fty       = expandSyn mi fty0
                    given     = maybe Absent suppliedValue (Map.lookup fname fieldMap)
              ]
            -- where a field left out takes its default, a key that matches no
            -- field is refused, as the JSON decoder refuses it (review M1;
            -- decided overnight 2026-10-02, pending Meng's review)
            declNames = [ f | (f, _, _) <- decl ]
            unknown   = [ k | (k, _) <- fields, k `notElem` declNames ]
            pathTo k  = Eval.renderPresumedPath (path <> [k])
            tookDefault = or [ True | (_, _, _, UseDefault _) <- decided ]
        when (tookDefault && not (null unknown)) $
          fillError (unrecognisedMessage "field" [ (pathTo k, pathTo <$> nearestName k declNames) | k <- unknown ])
        argExprs <- forM decided $ \(fname, fty, fieldPath, decision) -> do
          let fieldTxt  = "field '" <> Eval.renderPresumedPath fieldPath <> "'"
          case decision of
            UseDefault d                   -> rootFill ctx fieldPath d
            UseNothing                     -> rootFill ctx fieldPath nothingExpr
            NullIsNothing                  -> pure nothingExpr
            RefuseMissing why              -> fillError (fieldTxt <> " is missing" <> withheldText why)
            RefuseNull spelling hasDefault -> fillError (fieldTxt <> " " <> nullRefusalText spelling hasDefault)
            UseValue                       -> fnLiteralToExprTyped mi ctx fieldPath fty (Map.lookup fname fieldMap)
        pure (App emptyAnno ctorRef argExprs)
    | otherwise ->
        fillError "FnObject but expected type is not a known record"
  FnUnknown   -> fillError "unknown value for a non-MAYBE parameter"
  FnUncertain -> fillError "uncertain value is not supported in direct evaluation"

-- | Get the function's Resolved name from the compiled decide
getFunctionResolved :: Decide Resolved -> Resolved
getFunctionResolved (MkDecide _ _ (MkAppForm _ funName _ _) _) = funName

-- | Build the function call expression from function name and argument expressions
-- Arguments must be in the correct order (matching the function signature)
buildFunctionCallExpr :: Resolved -> [Expr Resolved] -> Expr Resolved
buildFunctionCallExpr funName args =
  App emptyAnno funName args

-- | In 'evaluateWithCompiled', whether a request takes the wrapper path:
-- when any supplied value holds an 'FnUncertain' (@{}@) or an 'FnUnknown'
-- (@null@), anywhere in it, the top level included, and in a slot of any
-- type. The test is conservative: the direct path could express some of
-- these (a @null@ in a MAYBE slot is NOTHING in 'fnLiteralToExprTyped'), but
-- not all. It handles everything else, records, enums and lists included.
-- A module that did not precompile takes the wrapper path whatever this says
-- ('createFunction').
--
-- A 'Nothing' does not take it. That is a parameter left out, a top-level
-- @null@ on the single evaluation endpoint, which 'FnArguments' decodes as a
-- key with no value, or an MCP argument that fails to parse
-- ('parseFnLiteral'). The direct path then fills the input's default, makes
-- a MAYBE NOTHING, or refuses it ('L4.Presumption.fillDecision'). MCP and
-- the batch endpoint decode a top-level @null@ as 'FnUnknown' instead;
-- 'evaluateWithCompiled' reads it as the key with no value that
-- @/evaluation@ reads ('topLevelNull'), before it asks this, so it does not
-- take the wrapper path (smucclaw/l4-ide#1021). A @null@ inside a record or a
-- list still does.
requiresWrapperEvaluation :: [(Text, Maybe FnLiteral)] -> Bool
requiresWrapperEvaluation = any (\(_, mVal) -> maybe False needsWrapper mVal)
  where
    needsWrapper :: FnLiteral -> Bool
    needsWrapper FnUncertain    = True
    needsWrapper FnUnknown      = True
    needsWrapper (FnArray xs)   = any needsWrapper xs
    needsWrapper (FnObject kvs) = any (needsWrapper . snd) kvs
    needsWrapper _              = False

-- | The defaults a request may leave an input out for, by input name: the
-- export's own GIVENs that carry a TYPICALLY, and the section GIVENs it reads
-- that carry one (W3 of specs/todo/TYPICALLY-ONE-BEHAVIOUR-SPEC.md). A written
-- ASSUME's TYPICALLY is not one yet, because @#EVAL@ does not honour it either
-- (W6; 'L4.Export.honouredDefault').
inputDefaults :: Module Resolved -> Decide Resolved -> Map Text (Expr Resolved)
inputDefaults m decide@(MkDecide _ (MkTypeSig _ (MkGivenSig _ otns) _) _ _) =
  Map.fromList $
    [ (nameText r, d) | MkOptionallyTypedName _ r _ (Just d) <- otns ]
    <> [ (nameText r, d)
       | (r, _) <- extractAssumeParamResolveds m decide
       , Just b <- [Map.lookup (getUnique r) binders]
       , Just d <- [b.typically]
       ]
  where
    binders = sectionBinders m
    nameText r = rawNameToText (rawName (getActual r))

-- | What a request's top-level arguments that name no input come to, once for
-- the request on every path ('L4.Presumption.UnknownName'): the decoders check
-- the records inside.
--
-- Where an input left out of the request takes its default (presumption
-- soft), such an argument is refused, naming it and the nearest input, rather
-- than ignored: it may misspell the input left out, which would otherwise take
-- its default with no error (review M1; decided overnight 2026-10-02, pending
-- Meng's review, spec §4.1). With presumption hard it is refused wherever it
-- is. Otherwise it is ignored as before, and the answer carries one warning for
-- each, the list this returns (legalese\/l4-ide#1390; the second and third are
-- assumed, not ruled, 2026-12-26: decided by Claude, pending Meng's review,
-- spec §4.1).
--
-- The inputs it is given are 'requestNames': what the function's published
-- schema lists, and not only what the rule declares, because a caller that
-- follows the schema must be answered, and under hard not refused.
--
-- @presumption@ and @evalBackend@ sent among the arguments are not inputs: the
-- request reads them beside @arguments@, so a caller who put one inside was
-- answered without it, and the report says that instead of the general
-- sentence ('besideSentence').
refuseUnknownArguments
  :: Monad m
  => Presumption
  -> Map Text (Expr Resolved)   -- ^ the defaults a request may leave an input out for
  -> [Text]                     -- ^ the inputs, in declaration order
  -> [(Text, Maybe FnLiteral)]
  -> ExceptT EvaluatorError m [Text]
refuseUnknownArguments presumption defaults inputs params
  | null unknown = pure []
  | presumption == PresumeHard = throwError $ InterpreterError $
      Text.intercalate ". " $
        unknownNamesText UnknownRefusedHard "parameter" [ (k, nearbyName k inputs) | k <- unknown ]
          : [ besideSentence k | k <- unknown, k `elem` besideInputs ]
  | tookDefault = throwError $ InterpreterError $
      unrecognisedMessage "parameter" [ (k, nearestName k inputs) | k <- unknown ]
  | otherwise = pure
      [ if k `elem` besideInputs
          then "Unknown parameter '" <> k <> "'. " <> besideSentence k <> ", so it was ignored here"
                 <> (if k == "presumption" then " and the request was answered with presumption soft" else "")
          else unknownNamesText UnknownIgnored "parameter" [ (k, nearbyName k inputs) ]
      | k <- unknown ]
  where
    given       = map fst params
    tookDefault = any (`notElem` given) (Map.keys defaults)
    unknown     = [ k | k <- given, k `notElem` inputs ]

-- | What a request reads beside its @arguments@ ('FnArguments'), which is not
-- an input when it is sent among them.
besideInputs :: [Text]
besideInputs = ["presumption", "evalBackend", "fnEvalBackend"]

-- | Why such a name found among the arguments was not read. The register is
-- that of 'McpServer''s @presumptionBesideArgumentsMessage@, for the mistake
-- the other way round.
besideSentence :: Text -> Text
besideSentence k
  | k == "presumption" =
      "`presumption` is read at the top level of the request, beside `arguments` (beside `cases` in a batch), and not as an input"
  | otherwise =
      -- only /evaluation reads the backend, and beside @arguments@
      "`" <> k <> "` is read at the top level of an evaluation request, beside `arguments`, and not as an input"

-- | The names a request may carry for a function: its inputs in declaration
-- order, then every other name its published schema lists. A deployed file may
-- read a name it never declares (a name the checker reports as out of scope is
-- promoted to an implicit parameter, 'Compiler'), and the schema of every
-- export of that file lists it, required, whether or not that export reads it.
requestNames :: FunctionDeclaration -> [Text] -> [Text]
requestNames fnDecl declared =
  declared <> [ n | n <- Set.toList fnDecl.longNames, n `notElem` declared ]

-- | A function's inputs in declaration order: its GIVENs, then the ASSUMEs
-- (section GIVENs included) it reads.
inputNames :: Module Resolved -> Decide Resolved -> [Text]
inputNames m decide =
  map fst (extractParamTypes decide)
    <> [ rawNameToText (rawName (getActual r)) | (r, _) <- extractAssumeParamResolveds m decide ]

-- | Every input name a function takes: its GIVENs and the ASSUMEs (section
-- GIVENs included) it reads.
functionInputs :: CompiledModule -> Set.Set Text
functionInputs compiled =
  Set.fromList $
    map fst (extractParamTypes compiled.compiledDecide)
    <> [ rawNameToText (rawName (getActual r))
       | (r, _) <- extractAssumeParamResolveds compiled.compiledModule compiled.compiledDecide ]

-- | The evaluator's configuration for one request: the presumption switch
-- (T4) goes to discharge and the JSON decoder alike. A wrapper decodes the
-- request into 'requestRecordName', and that decode is the one the switch
-- reaches (T4b); the direct path has no request decode.
requestEvalConfig :: TracePolicy -> Presumption -> Bool -> IO Eval.EvalConfig
requestEvalConfig policy presumption viaWrapper = do
  fixedNow <- Eval.readFixedNowEnv
  cfg <- Eval.resolveEvalConfig fixedNow policy
  -- Only the wrapper path evaluates off the calling thread (a Shake rule), so
  -- only there does the evaluator have to set the allocation limit itself;
  -- the direct path runs under the counter 'withEvalLimits' set, and setting
  -- it again would reset that counter (smucclaw/l4-ide#1018).
  limit <- if viaWrapper
    then do
      mBytes <- currentAllocationLimit
      for mBytes \bytes -> Eval.MkAllocationLimit bytes <$> newIORef False
    else pure Nothing
  pure cfg
    { Eval.presumeDefaults = presumption == PresumeSoft
    , Eval.requestRecord   = if viaWrapper then Just requestRecordName else Nothing
    , Eval.allocationLimit = limit
      -- The service never prints a ledger row (its JSON drops the ledger),
      -- so it does not force the rows for display. Assumed, not ruled.
    , Eval.ledgerDisplay   = Eval.LedgerNotShown
      -- The sources of a deployment that is being served passed a new deploy's
      -- check, which refuses an IMPORT below a § heading, or are a stored
      -- deployment that a restore let through with one: see
      -- 'compiledEvalConfig'.
    , Eval.allowImportsUnderHeadings = True
      -- The answer goes to a program: a list is read to the list length limit,
      -- and one that goes past it is an error ('Eval.failedIfCut').
    , Eval.readWholeAnswer = True
    }

-- | A top-level @null@ is the same request on every surface: a key with no
-- value, as @/evaluation@ decodes it ('FnArguments'). MCP and the batch
-- endpoint decode it as 'FnUnknown', a value, which sent the request down the
-- wrapper path, where a BOOLEAN input became the assumed term
-- @p (not supplied)@ and the answer depended on the order of the operands
-- (smucclaw/l4-ide#1021). Read as a key with no value, it is T3's @null@: an
-- input that is not a MAYBE is refused, naming it, and never takes its
-- default ('L4.Presumption.fillDecision', 'RefuseNull'); a MAYBE takes NOTHING.
topLevelNull :: (Text, Maybe FnLiteral) -> (Text, Maybe FnLiteral)
topLevelNull (name, Just FnUnknown) = (name, Nothing)
topLevelNull param = param

-- | Evaluate using precompiled module (fast path) - direct AST evaluation
-- This avoids the text round-trip through prettyLayout and re-parsing
-- Sends a request to the wrapper path instead when it holds a @{}@ anywhere,
-- or a @null@ the decoder kept as a value, inside a record or list
-- ('requiresWrapperEvaluation'). A @null@ at the top level does not: it is
-- the same on every surface ('topLevelNull').
evaluateWithCompiled
  :: FilePath
  -> FunctionDeclaration
  -> CompiledModule
  -> Text  -- ^ Original source text (for wrapper fallback)
  -> ModuleContext  -- ^ Module context (for wrapper fallback IMPORT resolution)
  -> [(Text, Maybe FnLiteral)]
  -> TraceLevel
  -> Bool
  -> Presumption
  -> ExceptT EvaluatorError IO ResponseWithReason
evaluateWithCompiled filepath fnDecl compiled sourceText modContext params0 traceLevel includeGraphViz presumption = do
  -- One entry per GIVEN: Nothing for one left out, or for a top-level null,
  -- which every surface now sends as /evaluation does ('topLevelNull').
  let params = map topLevelNull params0
      expectedParams = map fst (extractParamTypes compiled.compiledDecide)
      inputMap = Map.fromList params
      -- join flattens Maybe (Maybe FnLiteral) -> Maybe FnLiteral
      fullParams = [(name, join $ Map.lookup name inputMap) | name <- expectedParams]
      -- ASSUMEs referenced by the function body — promoted to parameters in
      -- the schema, and bound by 'rewriteModuleAssumes' in 'evaluateDirectAST'.
      assumeRefs = extractAssumeParamResolveds compiled.compiledModule compiled.compiledDecide
      assumeNameOf r = rawNameToText (rawName (getActual r))
      assumeValues = [(assumeNameOf r, join $ Map.lookup (assumeNameOf r) inputMap) | (r, _) <- assumeRefs]

  warnings <- refuseUnknownArguments presumption
    (inputDefaults compiled.compiledModule compiled.compiledDecide)
    (requestNames fnDecl (inputNames compiled.compiledModule compiled.compiledDecide)) params

  checkWireForms compiled params

  -- Take the wrapper path only for a @{}@ anywhere, or a @null@ the decoder
  -- kept as a value: inside a record or list ('requiresWrapperEvaluation'). A
  -- parameter left out, or a top-level @null@, stays on the direct path, and
  -- so do the ASSUMEs, which 'evaluateDirectAST' binds by 'rewriteModuleAssumes'.
  -- The answer carries what the request sent that no input takes, whichever
  -- path answered it.
  answer <- if requiresWrapperEvaluation (fullParams ++ assumeValues)
    then do
      -- A top-level @null@ is refused wherever the request goes: a @{}@ or a
      -- nested @null@ elsewhere in it must not hand it to a wrapper where a
      -- BOOLEAN would be an assumed term ('refuseTopLevelNulls').
      refuseTopLevelNulls presumption compiled inputMap
      evaluateWithWrapper filepath fnDecl compiled sourceText modContext params traceLevel includeGraphViz presumption
    else evaluateDirectAST compiled inputMap assumeRefs traceLevel includeGraphViz presumption
  pure answer { warnings }

-- | Refuse every top-level @null@ for an input that is not a @MAYBE@, in the
-- words the direct path uses ('rootInputExpr': @Parameter 'p' is null, which
-- means the value is not known: supply a value@), before a request that the
-- wrapper path evaluates is built. T3 gives a @null@ the meaning "not known",
-- which never takes a default, and that must not depend on what else the
-- request holds: a @{}@ in another input, or a @null@ inside a record, sends the
-- whole request to the wrapper, where a BOOLEAN @null@ is an assumed term that
-- is refused only if the rule reads it, so the answer used to turn on the order
-- of the operands (review round 1 of smucclaw/l4-ide#1021). A @{}@ IN PLACE of
-- an input is not checked here: it is "uncertain" and the wrapper treats it as
-- an assumed term, the documented early/late split.
refuseTopLevelNulls
  :: Monad m
  => Presumption -> CompiledModule -> Map Text (Maybe FnLiteral) -> ExceptT EvaluatorError m ()
refuseTopLevelNulls presumption compiled inputMap =
  unless (null refusals) $ throwError $ InterpreterError (Text.intercalate "\n" refusals)
  where
    mi        = buildModuleInfo compiled.compiledAllDeclares
    defaults  = inputDefaults compiled.compiledModule compiled.compiledDecide
    binders   = sectionBinders compiled.compiledModule
    nameOf r  = rawNameToText (rawName (getActual r))
    inputs =
      [ ("Parameter '" <> name <> "'", name, ty) | (name, ty) <- extractParamTypes compiled.compiledDecide ]
      <> [ (label, nm, ty)
         | (r, ty) <- extractAssumeParamResolveds compiled.compiledModule compiled.compiledDecide
         , let nm = nameOf r
               -- as the direct path labels them: a section GIVEN is a parameter
               label | Map.member (getUnique r) binders = "Parameter '" <> nm <> "'"
                     | otherwise = "ASSUME '" <> nm <> "'"
         ]
    refusals =
      [ label <> " " <> nullRefusalText spelling hasDefault
      | (label, name, ty) <- inputs
      , Just Nothing <- [Map.lookup name inputMap]
      , RefuseNull spelling hasDefault <-
          [fillDecision (presumption == PresumeSoft) (isJust (stripMaybe (expandSyn mi ty))) (Map.lookup name defaults) (suppliedIn inputMap name)]
      ]

-- | How the wrapper path decodes one request, decided once for the two
-- places that build a wrapper ('evaluateWithWrapper' and 'createFunction''s
-- fallback).
data WrapperPlan = WrapperPlan
  { wpBinders   :: [(Text, Type' Resolved)]
    -- ^ the section GIVENs the wrapper still supplies with @WITH@
  , wpFields    :: Map Text (Maybe Text)
    -- ^ the inputs whose @InputArgs@ field keeps the input's own type, not
    -- lifted to MAYBE, each with its @TYPICALLY@ as source text if it has one
  , wpArguments :: [(Text, Maybe FnLiteral)]
    -- ^ what the wrapper decodes
  , wpInputs    :: Set.Set Text
  }

-- | The plan. W1 lifts every input to MAYBE and binds NOTHING to "not
-- supplied", which suits a BOOLEAN (its placeholder is lazy, TU-wire-b) and
-- nothing else: any other input left out, or sent as @null@, made the whole
-- answer NOTHING and the request failed with "Evaluation produced unknown
-- value", naming nothing. So:
--
-- * a section GIVEN left out with a default, presumption soft, is not
--   supplied at all, and discharge fills it at the root (T6b);
-- * a BOOLEAN keeps W1's lifting (a defaulted one left out under soft is the
--   exception, filled from its TYPICALLY), and a left-out one is sent as
--   @null@ so that its NOTHING is W1's placeholder;
-- * a DATE, TIME or DATETIME keeps W1's lifting too, because the wrapper
--   converts it from a string, and is likewise sent as @null@;
-- * a MAYBE the author declared is decoded as itself and left absent, so
--   that the decoder fills its NOTHING (D7.3, reported) or, under hard,
--   refuses it (T1b);
-- * every other input keeps its own type and its TYPICALLY, so that the
--   decoder fills a left-out one, and refuses a missing or @null@ one by name
--   (T3) instead of the answer quietly becoming NOTHING.
wrapperPlan
  :: Presumption
  -> Module Resolved
  -> Decide Resolved
  -> [(Text, Maybe FnLiteral)]
  -> ([(Text, Type' Resolved)], [(Text, Type' Resolved)], [(Text, Type' Resolved)])
     -- ^ GIVENs, section GIVENs, ASSUMEs
  -> WrapperPlan
wrapperPlan presumption m decide params (givens, binders, assumes) =
  WrapperPlan
    { wpBinders   = filter (not . discharged) binders
    , wpFields    = Map.fromList
        [ (n, prettyLayout <$> Map.lookup n defaults)
        | (n, ty) <- givens <> filter (not . discharged) binders <> assumes
        , ownType n ty
        ]
    , wpArguments = params <>
        [ (n, Nothing)
        | i@(n, ty) <- givens <> binders <> assumes
        , not (supplied n), not (discharged i)
        , isNothing (stripMaybe ty), not (ownType n ty)
        ]
    , wpInputs    = Set.fromList (map fst (givens <> binders <> assumes))
    }
  where
    soft        = presumption == PresumeSoft
    defaults    = inputDefaults m decide
    supplied n  = n `elem` map fst params
    hasDefault n = Map.member n defaults
    discharged (n, _) = soft && not (supplied n) && hasDefault n && n `elem` map fst binders
    isBoolean (TyApp _ name []) = getUnique name == TypeCheck.booleanUnique
    isBoolean _                 = False
    isTemporal (TyApp _ name []) =
      getUnique name `elem` [TypeCheck.dateUnique, TypeCheck.timeUnique, TypeCheck.datetimeUnique]
    isTemporal _ = False
    ownType n ty
      | isJust (stripMaybe ty) = False
      | isBoolean ty           = soft && not (supplied n) && hasDefault n
      | isTemporal ty          = False
      | otherwise              = True

-- | The request's @presumed@ list on the wrapper path ('Eval.requestPresumed'),
-- mapping the wrapper's field names back to the inputs'.
wrapperPresumed :: WrapperPlan -> [Eval.Presumed] -> [Text]
wrapperPresumed plan =
  Eval.requestPresumed unInputField plan.wpInputs

-- | The trace of a wrapper's run, with the @declared at@ of each default put
-- where the author wrote the default.
--
-- A wrapper is evaluated as the author's source followed by generated code, and
-- a range reported from it can be wrong in two ways:
--
-- * the generated @InputArgs@ record copies a rule @GIVEN@'s @TYPICALLY@, and the
--   decoder fills the field from that copy, so the range is of the generated
--   text; it is replaced by the range of the author's own default
--   ('inputDefaults');
-- * a range in the module under evaluation, which is named for the wrapper, is
--   put back in the module the function was compiled from. Its lines are the
--   author's, because the directives filtered from the source leave blank lines
--   ('filterIdeDirectivesText').
--
-- A range in any other module, an import's, is already the author's.
wrapperTrace :: Module Resolved -> Decide Resolved -> Eval.EvalDirectiveResult -> Maybe EvalTrace
wrapperTrace m decide r = mapDefaultEvents relocate <$> r.trace
  where
    MkModule _ authorUri _ = m
    wrapperUri = (\ rng -> rng.moduleUri) <$> r.range
    authors = Map.mapMaybe rangeOf (inputDefaults m decide)
    relocate p = MkPresumed { path = p.path, origin = p.origin, declaredAt = placed p, valueText = p.valueText }
    placed p = case (p.origin, p.path, p.declaredAt) of
      (FromRequest, [field], _)
        | Just at <- Map.lookup (unInputField field) authors -> Just at
      (_, _, Just rng)
        | Just rng.moduleUri == wrapperUri -> Just (MkSrcRange rng.start rng.end rng.length authorUri)
      (_, _, declared) -> declared

-- | The wrapper names a field @x (input)@ ('Backend.CodeGen.inputFieldName');
-- messages and @presumed@ name the input.
unInputField :: Text -> Text
unInputField n = fromMaybe n (Text.stripSuffix " (input)" n)

-- | A decode error from the wrapper, with the wrapper's field names put back
-- to the inputs' (review m6): @'cfg (input).timeout'@ is @'cfg.timeout'@, and
-- @'people (input)[0]'@ is @'people[0]'@.
unInputFieldsIn :: Text -> Text
unInputFieldsIn =
  Text.replace " (input)." "." . Text.replace " (input)[" "[" . Text.replace " (input)'" "'"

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

-- | Direct AST evaluation (fast path), for a request with no @{}@ in it and
-- no @null@ the decoder kept as a value ('requiresWrapperEvaluation');
-- records, enums and lists included.
-- Each supplied ASSUME is bound by installing a nullary DECIDE at the
-- ASSUME's own address in the module ('rewriteModuleAssumes'): the
-- exported body and every helper it reaches resolve the ASSUME by its
-- 'Unique', and the module's own definitions are evaluated fresh per
-- call, so all of them see the supplied value. A LET around the call (or
-- around the inlined body) would not: a helper's closure captures the
-- module environment, where the ASSUME is still 'ValAssumed'. A section
-- GIVEN's elaboration is bound the same way but stays on its section's
-- heading ('BindAssume'), so that discharge still makes every rule that reads
-- it a function of it: an inner @WITH@ that overrides it for one call
-- would otherwise reach the evaluator undischarged (smucclaw/l4-ide#1000).
--
-- An input the request left out that has a default takes it while
-- presumption is soft (W3): a GIVEN, or a record field inside any input, by a
-- root fill ('RootFill'), and a section GIVEN by leaving its ASSUME in place,
-- so that discharge fills it at the root as it does for @#EVAL@ (T6b). Either
-- way the evaluator reports the default only if it is forced.
evaluateDirectAST
  :: CompiledModule
  -> Map Text (Maybe FnLiteral)           -- ^ the request's arguments: absent, @null@ ('Nothing'), or a value
  -> [(Resolved, Type' Resolved)]         -- ^ ASSUMEs read by the export (transitively)
  -> TraceLevel
  -> Bool
  -> Presumption
  -> ExceptT EvaluatorError IO ResponseWithReason
evaluateDirectAST compiled inputMap assumeRefs traceLevel includeGraphViz presumption = do
  -- Build once per call: a lookup of every record / enum declaration in
  -- the compiled module so 'fnLiteralToExprTyped' can construct record
  -- literals and enum variants without re-running the typechecker.
  let moduleInfo = buildModuleInfo compiled.compiledAllDeclares
      paramTypes = extractParamTypes compiled.compiledDecide
      defaults   = inputDefaults compiled.compiledModule compiled.compiledDecide
      binders    = sectionBinders compiled.compiledModule
      soft       = presumption == PresumeSoft
      MkModule _ moduleUri _ = compiled.compiledModule
      ctx        = FillCtx { fcSoft = soft, fcUri = moduleUri }
      nameOf r   = rawNameToText (rawName (getActual r))

  ((argExprs, assumeExprList), (_, fills)) <- either (throwError . InterpreterError) pure $ runStateT
    ( do
        args <- forM paramTypes $ \(name, ty) ->
          attempt $ rootInputExpr moduleInfo ctx defaults ("Parameter '" <> name <> "'") name ty (suppliedIn inputMap name)
        assumes <- forM assumeRefs $ \(assumeRes, assumeTy) -> do
          let nm = nameOf assumeRes
              supplied = suppliedIn inputMap nm
              isBinder = Map.member (getUnique assumeRes) binders
              -- a section GIVEN is a parameter of the function, as the
              -- schema publishes it; only a written ASSUME is called one
              label | isBinder  = "Parameter '" <> nm <> "'"
                    | otherwise = "ASSUME '" <> nm <> "'"
          case supplied of
            -- a section GIVEN the request left out, with a default: discharge fills it
            Absent
              | soft
              , isBinder
              , Map.member nm defaults -> pure (Right Nothing)
            _ -> attempt $
                   Just . (getUnique assumeRes,) <$> rootInputExpr moduleInfo ctx defaults label nm assumeTy supplied
        -- every input that cannot be converted is named, not just the first
        case lefts args <> lefts assumes of
          []   -> pure (rights args, catMaybes (rights assumes))
          errs -> fillError (Text.intercalate "\n" errs)
    ) (0, [])
  let assumeExprs = Map.fromList assumeExprList

  -- The replacement DECIDE keeps the ASSUME's own type signature and app
  -- form (hence its Resolved and Unique), so every reference in the
  -- module — in the export or in a helper — now finds a value there.
  let bindAssume (MkAssume _ tySig appForm@(MkAppForm _ r _ _) _ _) =
        case Map.lookup (getUnique r) assumeExprs of
          Nothing        -> KeepAssume
          Just valueExpr ->
            let bound = Decide emptyAnno (MkDecide emptyAnno tySig appForm valueExpr)
            -- a section GIVEN stays one, so that discharge still makes the rules
            -- that read it functions of it and an inner WITH has something to
            -- override (smucclaw/l4-ide#1000); a written ASSUME is a plain value
            in if Map.member (getUnique r) binders then BindAssume bound else ReplaceAssume bound
      boundModule = addRootFills fills (rewriteModuleAssumes bindAssume compiled.compiledModule)
      rootFills = Map.fromList [ (getUnique f.fillRef, f.fillPresumed) | f <- fills ]
      callExpr = buildFunctionCallExpr (getFunctionResolved compiled.compiledDecide) argExprs

  -- Configure evaluation with tracing based on trace level
  let evalTracePolicy = case traceLevel of
        TraceNone -> apiDefaultPolicy
        TraceFull -> TracePolicy
          { evalDirectiveTrace = TracePolicy.CollectTrace (TracePolicy.TraceOptions TracePolicy.TextTrace TracePolicy.ApiResponse GraphViz.defaultGraphVizOptions)
          , evaltraceDirectiveTrace = TracePolicy.CollectTrace (TracePolicy.TraceOptions TracePolicy.TextTrace TracePolicy.ApiResponse GraphViz.defaultGraphVizOptions)
          }

  -- Evaluate the expression directly using the precompiled module
  evalConfig <- liftIO $ requestEvalConfig evalTracePolicy presumption False

  -- Pass the pre-computed import environment
  -- The module's own definitions are evaluated fresh each time, but imports
  -- need their References to be pre-allocated
  -- The bundle's DECLAREs, the imports' included, so that a decode the rules
  -- make into an imported record fills its field defaults here as it does on
  -- the wrapper path and in batch (review M3).
  mResult <- liftIO $ Eval.execEvalExprInContextOfModuleWith
    evalConfig
    compiled.compiledEntityInfo
    rootFills
    compiled.compiledAllDeclares
    callExpr
    (compiled.compiledImportEnv, boundModule)

  -- Handle result
  case mResult of
    Nothing -> throwError $ InterpreterError "L4: Expression evaluation failed."
    Just r@Eval.MkEvalDirectiveResult{result, trace} ->
      handleEvalResultDirect compiled.compiledUndeclared compiled.compiledEntityInfo result trace traceLevel includeGraphViz compiled.compiledModule
        (Eval.requestPresumed id (functionInputs compiled) r.presumed)

-- | Add each root fill to the module as a 0-ary definition of its default.
-- At the top of the module, so nothing it is appended to can capture it.
addRootFills :: [RootFill] -> Module Resolved -> Module Resolved
addRootFills [] m = m
addRootFills fills (MkModule ann uri (MkSection sann n aka g decls)) =
  MkModule ann uri (MkSection sann n aka g (map fillDecl (reverse fills) <> decls))
  where
    fillDecl f =
      Decide emptyAnno
        (MkDecide emptyAnno
          (MkTypeSig emptyAnno (MkGivenSig emptyAnno []) Nothing)
          (MkAppForm emptyAnno f.fillRef [] Nothing)
          f.fillBody)

-- | Handle evaluation result (simplified version for direct evaluation)
handleEvalResultDirect
  :: UndeclaredNames
  -> EntityInfo
  -> Eval.EvalDirectiveValue
  -> Maybe EvalTrace
  -> TraceLevel
  -> Bool
  -> Module Resolved
  -> [Text]
  -> ExceptT EvaluatorError IO ResponseWithReason
handleEvalResultDirect undeclared ei result trace traceLevel includeGraphViz mModule presumed = case result of
  Eval.Assertion _ -> throwError $ InterpreterError "L4: Got an assertion instead of a normal result."
  Eval.Reduction (Eval.ReducedRefused ref) -> throwError $ EvaluatorRefused ref.message presumed
  Eval.Reduction (Eval.ReducedErrored evalExc) -> throwError $ InterpreterError $ evalExceptionText undeclared evalExc
  -- as the Stuck it used to be (UNKNOWN-EVALUATION-SPEC §4.7.4)
  Eval.Reduction o@(Eval.ReducedUndetermined _) -> throwError $ InterpreterError $ Eval.prettyReductionOutcome o
  -- an answer that stops short of the value, at the depth or list limit, is
  -- refused with the limit's name, not answered with a null in the place of
  -- the rest (smucclaw/l4-ide#1005)
  Eval.Reduction (Eval.Reduced val) | Just cut <- cutOf val -> throwError $ InterpreterError (cutMessage cut)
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
      , presumed = presumed
      , warnings = []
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
    in Just $ backquoted r <> " is read in " <> d.undeclaredFile <> " and never declared, so " <> noValue
         <> declareAdvice d "it" asInput
  _ -> do
    d <- Map.lookup (getUnique r).moduleUri undeclared
    let them = case d.undeclaredNames of
          [_] -> "it"
          _ -> "them"
    Just $ backquoted r <> " is defined in " <> d.undeclaredFile <> ", which is not evaluated, because it reads "
      <> listedNames d.undeclaredNames <> " and never declares " <> them <> ". "
      <> declareAdvice d them ""

-- | What to do about names that a file reads and never declares: @them@ is "it"
-- or "them", and @how@ says what to declare them as, or is empty.
declareAdvice :: Undeclared -> Text -> Text -> Text
declareAdvice d them how = case d.undeclaredMissing of
  [] -> "Declare " <> them <> " in " <> d.undeclaredFile <> how <> (if Text.null how then "" else ",") <> " and deploy again."
  missing ->
    let (which, that) = case missing of
          [_] -> ("which is", "that module")
          _ -> ("which are", "those modules")
    in d.undeclaredFile <> " imports " <> listedNames missing <> ", " <> which
         <> " neither a file of the deployment nor a module of the standard library. "
         <> "Add " <> that <> " to the deployment, or declare " <> them <> " in " <> d.undeclaredFile <> how <> ", and deploy again."

listedNames :: [Text] -> Text
listedNames = \case
  [] -> ""
  [n] -> n
  ns -> Text.intercalate ", " (init ns) <> " and " <> last ns

-- | The file that reads a name and never declares it, and why that matters, for
-- a report that is made before any call ('UndeclaredReach'). The words are those
-- of 'notInScopeAnswer', so that the report and the call's own answer can be
-- matched. The last argument says whether a function of a file that imports that
-- file needs something it defines: then the whole file is missing there, and
-- declaring the name as an ASSUME would not help. 'Nothing' for a file that
-- declares all it reads.
undeclaredNameReason :: UndeclaredNames -> NormalizedUri -> Text -> Bool -> Maybe (Text, Text)
undeclaredNameReason undeclared uri name imported = do
  d <- Map.lookup uri undeclared
  let file = d.undeclaredFile
      readIn = backquoted (MkName emptyAnno (NormalName name)) <> " is read in " <> file <> " and never declared, so "
  Just
    ( file
    , if imported
        then readIn <> file <> " is not evaluated for a file that imports it, and nothing it defines has a value there. "
          <> declareAdvice d "it" ""
        -- not "as a GIVEN or an ASSUME", which helps a function and no contract
        else readIn <> noValue <> declareAdvice d "it" ""
    )

-- | The two halves of a sentence that 'notInScopeAnswer' and
-- 'undeclaredNameReason' share.
noValue, asInput :: Text
noValue = "it has no value, even when the call gives it one. "
asInput = ", as a GIVEN or an ASSUME"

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
        -- the rule's own work, on the same imports ('Rules.evaluateOn', which
        -- also gives the imported modules' DECLAREs to the evaluator)
        imports <- Rules.dependencyImports uri
        Just <$> Rules.evaluateOn evalConfig imports tc
      _ -> pure Nothing

-- | Wrapper-based evaluation (fallback for FnObject parameters)
-- Uses JSONDECODE to handle complex record types
-- | The inputs a function reads that are not its own GIVENs, split into
-- section GIVENs, which the wrapper supplies with WITH, and genuine ASSUMEs,
-- which it cannot supply. Both arrive as ASSUMEs, because a
-- section GIVEN is elaborated into one ('L4.Desugar.elaborateSectionBinder').
splitAssumeParams
  :: Module Resolved
  -> Decide Resolved
  -> ([(Text, Type' Resolved)], [(Text, Type' Resolved)])
splitAssumeParams m decide =
  let binders = sectionBinders m
      named = [ (rawNameToText (rawName (getActual r)), ty, Map.member (getUnique r) binders)
              | (r, ty) <- extractAssumeParamResolveds m decide ]
  in ( [ (n, ty) | (n, ty, True) <- named ]
     , [ (n, ty) | (n, ty, False) <- named ] )

evaluateWithWrapper
  :: FilePath
  -> FunctionDeclaration
  -> CompiledModule
  -> Text  -- ^ Original source text
  -> ModuleContext  -- ^ Module context for IMPORT resolution
  -> [(Text, Maybe FnLiteral)]
  -> TraceLevel
  -> Bool
  -> Presumption
  -> ExceptT EvaluatorError IO ResponseWithReason
evaluateWithWrapper filepath fnDecl compiled sourceText modContext params traceLevel includeGraphViz presumption = do
  -- Extract parameter types from the compiled function definition
  let givenParamTypes = extractParamTypes compiled.compiledDecide
      (binderParamTypes0, assumeParamTypes) = splitAssumeParams compiled.compiledModule compiled.compiledDecide
      plan = wrapperPlan presumption compiled.compiledModule compiled.compiledDecide params
               (givenParamTypes, binderParamTypes0, assumeParamTypes)

  -- Convert input parameters to JSON
  inputJson <- paramsToJson (todateReadable (givenParamTypes <> assumeParamTypes) plan.wpArguments)

  -- Generate wrapper code using existing code generation
  genCode <- case generateEvalWrapper fnDecl.name givenParamTypes plan.wpBinders assumeParamTypes plan.wpFields inputJson traceLevel of
    Left err -> throwError $ InterpreterError err
    Right gc -> pure gc

  -- The wrapper contains JSONDECODE and function application
  -- We evaluate the wrapper in the context of the precompiled module
  -- This avoids re-parsing and re-typechecking the main module
  (errs, mEvalRes) <- liftIO $ evaluateWrapperInContext presumption filepath genCode.generatedWrapper sourceText modContext

  -- Handle result
  case mEvalRes of
    Nothing -> throwError $ InterpreterError (mconcat errs)
    Just [r@Eval.MkEvalDirectiveResult{result}] ->
      handleEvalResult compiled.compiledUndeclared compiled.compiledEntityInfo result (wrapperTrace compiled.compiledModule compiled.compiledDecide r) fnDecl.name genCode plan.wpArguments traceLevel includeGraphViz compiled.compiledModule
        (wrapperPresumed plan r.presumed)
    Just [] -> throwError $ InterpreterError "L4: No #EVAL found in the program."
    Just _xs -> throwError $ InterpreterError "L4: More than ONE #EVAL found in the program."

-- | The inputs with each DATE the wrapper reads with TODATE written as TODATE
-- reads it. The wrapper reads a DATE input, written out at its head, with
-- TODATE ('Backend.MaybeLift.stringConversionFn'), and every other DATE with
-- JSONDECODE, which reads more forms ('jsonDateText'). So such an input is
-- written as the date JSONDECODE reads, "2026-01-05" for "2026-1-5", and the
-- wrapper reads the same dates at its head as in a field. A date with a time
-- after it, which the check before routing lets through for the direct path
-- ('directDateText'), is left as it is, and TODATE refuses it, as JSONDECODE
-- does in a field and as the wrapper did on unstable.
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
  :: Presumption
  -> FilePath
  -> Text  -- ^ Wrapper code containing #EVAL directive
  -> Text  -- ^ Original source text (preserves layout)
  -> ModuleContext  -- ^ Module context for IMPORT resolution
  -> IO ([Text], Maybe [Eval.EvalDirectiveResult])
evaluateWrapperInContext presumption filepath wrapperCode sourceText modContext = do
  -- Use original source text to preserve layout-sensitive formatting
  -- L4 is layout-sensitive (like Python), so prettyLayout can break indentation
  -- We filter IDE directives (#EVAL, #TRACE, etc.) using text-based filtering
  let filteredSource = filterIdeDirectivesText sourceText
      combinedProgram = filteredSource <> wrapperCode

  -- Evaluate the combined program using the original module context
  -- This ensures IMPORT statements can be resolved correctly
  evaluateModule presumption filepath combinedProgram modContext

-- | Filter IDE directives from source text while preserving layout
-- Removes lines starting with #EVAL, #TRACE, #EVALTRACE, #ASSERT, #CHECK
-- Also removes continuation lines for multiline directives (#TRACE ... WITH)
-- A continuation line is one that:
-- 1. Immediately follows a directive line or another continuation
-- 2. Is more indented than the directive line (or is a blank/comment line)
filterIdeDirectivesText :: Text -> Text
filterIdeDirectivesText = Text.unlines . filterLines . Text.lines
  where
    -- Filter lines, tracking whether we're inside a multiline directive.
    -- A line that is removed leaves an EMPTY line in its place, so that every
    -- line that stays keeps its number: the evaluation reports ranges, and
    -- the service quotes them (@declared at f.l4:9:49-53@) as the author's.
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
              in "" : go (Just baseIndent) rest
          | Just baseIndent <- mIndent, isContinuationLine baseIndent line =
              -- Continuation of a multiline directive - skip it
              "" : go mIndent rest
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
    -- line in a CRLF file among them, is blank. This counts characters: every
    -- whitespace character adds one. The lexer counts the same for all of them
    -- but a wide one such as U+3000, which it counts as two columns, and it
    -- refuses a tab in indentation, so a tab is not a case this has to get
    -- right. So this filter and the parser agree on whether a line is indented
    -- further than a directive, but for an indentation that holds a wide
    -- character.
    lineIndentation :: Text -> Int
    lineIndentation = Text.length . Text.takeWhile isSpace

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
  -- {} means "not known" as null does (T3), records included (review M2),
  -- and is sent as itself so that a refusal says what the request sent
  FnUncertain -> Aeson.object []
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
-- an evaluation that fails is 'Eval.ReducedErrored' and is refused. Nor can
-- the top-level value be the evaluator's 'Eval.Omitted' truncation marker:
-- 'Eval.nf' marks 'Eval.Omitted' only where a part of the value is past its
-- budget ('L4.Evaluate.ReadBudget'), and the value as a whole never is.
-- 'Eval.Omitted' appears only nested, and 'handleEvalResultDirect' refuses an
-- answer that has one, naming the limit that stopped it (smucclaw/l4-ide#1005).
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
  -> [Text]
  -> ExceptT EvaluatorError IO ResponseWithReason
handleEvalResult undeclared ei result trace fnName genCode params traceLevel includeGraphViz mModule presumed = do
  answer <- case (genCode.answerShape, result) of
    (WrappedInJust, Eval.Reduction (Eval.Reduced envelope)) ->
      openEnvelope envelope >>= \ case
        -- a bare unknown input inside the JUST is undetermined, as on the direct
        -- path (UNKNOWN-EVALUATION-SPEC §2.5; decided by Claude 2026-10-07,
        -- pending Meng's review)
        Eval.MkNF (Eval.ValAssumed r ty) ->
          throwError $ InterpreterError $ unInputFieldsIn $ Eval.prettyReductionOutcome $
            Eval.ReducedUndetermined (Eval.TInput r ty :| [])
        inner -> pure (Eval.Reduction (Eval.Reduced inner))
    -- the wrapper names an input's field @x (input)@: say @x@, as the direct path does
    (_, Eval.Reduction (Eval.ReducedErrored evalExc)) ->
      throwError $ InterpreterError $ unInputFieldsIn $ evalExceptionText undeclared evalExc
    -- an input still waited on was a 'Stuck' error before step 3 and said so the same way
    (_, Eval.Reduction o@(Eval.ReducedUndetermined _)) ->
      throwError $ InterpreterError $ unInputFieldsIn $ Eval.prettyReductionOutcome o
    _ -> pure result
  handleEvalResultDirect undeclared ei answer trace traceLevel includeGraphViz mModule presumed
  where
    openEnvelope = \case
      Eval.MkNF (Eval.ValConstructor con [inner])
        | getUnique con == TypeCheck.justUnique -> pure inner
      Eval.MkNF (Eval.ValConstructor con [])
        | getUnique con == TypeCheck.nothingUnique -> throwError (wrapperDeclined fnName genCode params)
      _ -> throwError $ InterpreterError "L4: the generated wrapper answered neither JUST nor NOTHING."

-- | Why a wrapper answered NOTHING. It does so without calling the function
-- for one of the two reasons given at 'requiredInputs': a required input is
-- absent, which here means left out, @null@ or @{}@; or a required DATE or TIME
-- string does not parse. A DATETIME string that does not read is not one of
-- them: DATETIME_FROM_TEXT stops the evaluation with the reader's own message
-- ('Backend.CodeGen.conversionOf'). A value of the wrong JSON type is not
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
    -- The wrapper's own parsers, those of TODATE and TOTIME, pick
    -- out the string that failed, so that with two such inputs this does not
    -- blame one the wrapper had read. The check before routing now refuses such
    -- a string first ('scalarFormError'), in words that start the same, so
    -- this is reached only if the two disagree.
    failing = [ c | c@(_, ty, s) <- unparsed, not (parses ty s) ]
    parses = \case
      "DATE"     -> isJust . parseDateText
      "TIME"     -> isJust . parseTimeText
      -- a DATETIME is read by DATETIME_FROM_TEXT, which stops with the reader's
      -- own words and never leaves the wrapper to decline for it
      "DATETIME" -> const True
      _          -> const False
    -- the direct path's labels: only an ASSUME the author wrote is called one
    label input
      | input.isWrittenAssume = "ASSUME '" <> input.inputName <> "'"
      | otherwise = "Parameter '" <> input.inputName <> "'"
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
            { runFunction = \params' _outFilter traceLevel includeGraphViz presumption ->
                evaluateWithCompiled filepath fnDecl compiled fnImpl moduleContext params' traceLevel includeGraphViz presumption
            }
      pure (runFn, Just compiled)

    Left _err -> do
      -- Slow path fallback: use original implementation
      let runFn = RunFunction
            { runFunction = \params' _outFilter traceLevel includeGraphViz presumption -> do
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
                let givenParamTypes = extractParamTypes funDecide
                    (binderParamTypes0, assumeParamTypes) = splitAssumeParams tcRes.module' funDecide
                    plan = wrapperPlan presumption tcRes.module' funDecide params'
                             (givenParamTypes, binderParamTypes0, assumeParamTypes)
                warnings <- refuseUnknownArguments presumption (inputDefaults tcRes.module' funDecide)
                  (requestNames fnDecl (inputNames tcRes.module' funDecide)) params'

                -- 3. Filter IDE directives from the original source text
                -- L4 is layout-sensitive, so we must preserve the original formatting
                let filteredSource = filterIdeDirectivesText fnImpl

                -- 4. Convert input parameters to JSON
                inputJson <- paramsToJson plan.wpArguments

                -- 5. Generate wrapper code
                genCode <- case generateEvalWrapper fnDecl.name givenParamTypes plan.wpBinders assumeParamTypes plan.wpFields inputJson traceLevel of
                  Left err -> throwError $ InterpreterError err
                  Right gc -> pure gc

                -- 6. Concatenate: filtered source + generated wrapper
                let l4Program = filteredSource <> genCode.generatedWrapper

                -- 7. Evaluate
                (errs, mEvalRes) <- evaluateModule presumption filepath l4Program moduleContext

                -- 8. Handle result
                answer <- case mEvalRes of
                  Nothing -> throwError $ InterpreterError (mconcat errs)
                  Just [r@Eval.MkEvalDirectiveResult{result}] ->
                    handleEvalResult (undeclaredNamesOf moduleContext [] tcRes) tcRes.entityInfo result (wrapperTrace tcRes.module' funDecide r) fnDecl.name genCode plan.wpArguments traceLevel includeGraphViz tcRes.module'
                      (wrapperPresumed plan r.presumed)
                  Just [] -> throwError $ InterpreterError "L4: No #EVAL found in the program."
                  Just _xs -> throwError $ InterpreterError "L4: More than ONE #EVAL found in the program."
                pure answer { warnings }
            }
      pure (runFn, Nothing)

-- | Create a 'RunFunction' from an already-compiled module.
-- Source text and module context are captured in the closure (once per file)
-- rather than stored in every CompiledModule, to reduce retained memory.
createRunFunctionFromCompiled :: FilePath -> FunctionDeclaration -> CompiledModule -> Text -> ModuleContext -> RunFunction
createRunFunctionFromCompiled filepath fnDecl compiled sourceText modContext =
  RunFunction
    { runFunction = \params' _outFilter traceLevel includeGraphViz presumption ->
        evaluateWithCompiled filepath fnDecl compiled sourceText modContext params' traceLevel includeGraphViz presumption
    }

-- | Extract parameter names and types from a DECIDE's GIVEN clause
extractParamTypes :: Decide Resolved -> [(Text, Type' Resolved)]
extractParamTypes (MkDecide _ (MkTypeSig _ (MkGivenSig _ typedNames) _) _ _) =
  mapMaybe extractTypedName typedNames
  where
    extractTypedName (MkOptionallyTypedName _ resolved (Just ty) _) =
      Just (rawNameToText (rawName $ getActual resolved), ty)
    extractTypedName (MkOptionallyTypedName _ resolved Nothing _) =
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
  goSection (MkSection _ _ _ _ decls) =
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
  evalConfig <- compiledEvalConfig apiDefaultPolicy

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
-- 'handleEvalResultDirect' refuses an answer with an 'Eval.Omitted' in it, so
-- this is not reached from there; it is not a value to hand on either.
nfToFnLiteral _  Eval.Omitted  = throwError $ InterpreterError (cutMessage CutDepth)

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
  -- A DATETIME answer is RFC 3339 in UTC, "2026-01-31T10:30:00Z", the form the
  -- published schema's `format: date-time` promises, whatever the value's zone
  -- (card W1, option B; see README, Answers). The compiled backend writes the
  -- same text, its fraction of a second rounded to the microsecond
  -- (jl4-mlir/runtime/jl4-runtime.mjs, formatDatetime).
  Eval.ValDateTime utc _tzName ->
    pure $ FnLitString (Text.pack (ISO8601.iso8601Show utc))
  Eval.ValString t -> pure $ FnLitString t
  Eval.ValNil -> pure $ FnArray []
  Eval.ValCons v1 v2 -> nfToFnLiteral ei v1 >>= \ l1 -> listToFnLiteral ei (DList.singleton l1) v2
  Eval.ValClosure{} -> throwError $ InterpreterError "#EVAL produced function closure."
  Eval.ValConnective{} -> throwError $ InterpreterError "#EVAL produced function closure."
  Eval.ValNullaryBuiltinFun{} -> throwError $ InterpreterError "#EVAL produced builtin closure."
  Eval.ValBinaryBuiltinFun{} -> throwError $ InterpreterError "#EVAL produced function closure."
  Eval.ValUnaryBuiltinFun{} -> throwError $ InterpreterError "#EVAL produced builtin closure."
  Eval.ValTernaryBuiltinFun{} -> throwError $ InterpreterError "#EVAL produced builtin closure."
  Eval.ValPartialTernary{} -> throwError $ InterpreterError "#EVAL produced partial closure."
  Eval.ValPartialTernary2{} -> throwError $ InterpreterError "#EVAL produced partial closure."
  -- Deontic values: serialize as structured JSON objects
  Eval.ValObligation _env party action opens due _followup _lest -> do
    partyLit <- serializeParty ei party
    let actionLit = serializeRAction action
    opensLit <- serializeOpening ei opens
    dueLit <- serializeDue ei due
    pure $ FnObject
      [ ("OBLIGATION", FnObject
          ( [ ("party", partyLit)
            , ("modal", actionLit.modal)
            , ("action", actionLit.actionPat)
            ]
            -- the window's opening edge (EVERY-EACH-QUANTIFIER-SPEC §5.1.2),
            -- present only when the obligation has one still to reach, so
            -- the object of an obligation without an AFTER is unchanged
            <> [ ("opens", o) | Just o <- [opensLit] ]
            <> [ ("deadline", dueLit) ]
          ))
      ]

  Eval.ValBreached reason -> do
    reasonLit <- serializeBreachReason ei reason
    pure $ FnObject [("BREACH", reasonLit)]

  -- a normal form never holds one ('L4.EvaluateLazy.nf'); its answer, if so
  Eval.ValHeld answer _ -> valueToFnLiteral ei answer
  Eval.ValGroup shown _ -> valueToFnLiteral ei shown

  -- a part that is running, and the lines that can end it
  Eval.ValROp _env Eval.ValRUntil part closings -> do
    partLit <- serializeEitherValue ei part
    pure $ FnObject [("UNTIL", FnArray (FnLitString <$> endingTexts closings)), ("PART", partLit)]

  Eval.ValROp _env op left right -> do
    leftLit <- serializeEitherValue ei left
    rightLit <- serializeEitherValue ei right
    let opStr = case op of
          Eval.ValROr  -> "OR" :: Text
          Eval.ValRAnd -> "AND"
    pure $ FnObject
      [ (opStr, FnArray [leftLit, rightLit])
      ]

  -- An armed-but-unrun EVERY: the cast has not been drawn yet, so there are no
  -- member obligations to serialize. Report the source form.
  Eval.ValQuantified _env deonton ->
    pure $ FnObject [("EVERY", FnLitString (prettyLayout deonton))]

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
  Eval.ValAssumed var _ ->
    throwError $ InterpreterError $ "#EVAL produced ASSUME: " <> prettyLayout var
  -- a result that holds a term is undetermined, not a value, so this is only
  -- for completeness
  Eval.ValTerm t ->
    throwError $ InterpreterError $ "#EVAL produced an unknown: " <> prettyLayout t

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
listToFnLiteral _  acc Eval.Omitted                      = throwError $ InterpreterError (cutMessage (CutList (length acc)))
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
-- value, a string say, is rule source (R2, 2026-10-12: rule source printed
-- anywhere is escaped), and so is a pattern that is not a name at all. That
-- source is spelled as the command line spells an action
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
--
-- An unevaluated deadline is its source form, @5@ or — anchored (R-Q7,
-- EVERY-EACH-QUANTIFIER-SPEC §5.1.1) — @5 OF THE JOIN@; an evaluated one is
-- the remaining due, a number.
serializeDue :: (Monad m) => EntityInfo -> Either (Maybe (Deadline Resolved)) (Eval.Value Eval.NF) -> ExceptT EvaluatorError m FnLiteral
serializeDue _  (Left Nothing)   = pure FnUnknown
serializeDue _  (Left (Just dl)) = pure $ FnLitString (closingText dl)
  where
    -- a BEFORE carries its keyword, so that a client can tell the absolute
    -- edge from a duration; a WITHIN is its body, as before (R-Q7)
    closingText = \ case
      d@MkDeadline{} -> Print.prettyLayout d
      d@MkBefore{}   -> "BEFORE " <> Print.prettyLayout d
serializeDue ei (Right val)      = valueToFnLiteral ei val

-- | Serialize the window's opening edge (EVERY-EACH-QUANTIFIER-SPEC §5.1.2,
-- built 2026-09-16): its source form before the first event (@3 OF THE
-- JOIN@), the time still to run until it opens after — and nothing at all
-- when there is no opening edge or the window has already opened.
serializeOpening :: (Monad m) => EntityInfo -> Either (Maybe (Opening Resolved)) (Maybe (Eval.Value Eval.NF)) -> ExceptT EvaluatorError m (Maybe FnLiteral)
serializeOpening _  (Left Nothing)    = pure Nothing
serializeOpening _  (Left (Just o))   = pure (Just (FnLitString (Print.prettyLayout o)))
serializeOpening _  (Right Nothing)   = pure Nothing
serializeOpening ei (Right (Just val)) = Just <$> valueToFnLiteral ei val

-- | Serialize a breach reason to FnLiteral.
--
-- The blame set (R-T3, EVERY-EACH-QUANTIFIER-SPEC §6.1, built 2026-09-15;
-- per-entry detail and no dedup RULED the same day): a breach names every
-- obligation that failed, except that a lost @ROR@ names only the operands
-- that decide it (card S4 of the Semantics Rulings bench, 2026-12-16). On this wire the scalars (@obligatedParty@ \/
-- @obligationAction@ \/ @deadline@, or @party@ \/ @detail@) describe the
-- ANCHOR — the failure the breach's time comes from, one coherent obligation
-- — the array @obligatedParties@ \/ @parties@ is every party named in
-- operand \/ roll order with duplicates, @failures@ is one object per failed
-- obligation in the same order, and @anchor@ is the anchor's index into it.
-- For a single obligation's breach the arrays are one-element. The jl4-mlir
-- runtime mirrors this object byte-for-byte
-- (@jl4-mlir/runtime/jl4-runtime.mjs@, 'deonticBreachToWire'), so a key added
-- here is added there in the same change.
serializeBreachReason :: (Monad m) => EntityInfo -> Eval.ReasonForBreach Eval.NF -> ExceptT EvaluatorError m FnLiteral
serializeBreachReason ei = \case
  Eval.DeadlineMissed evParty evAction evTimestamp blame -> do
    evPartyLit <- nfToFnLiteral ei evParty
    evActionLit <- nfToFnLiteral ei evAction
    anchorLits <- case blame.anchor of
      Eval.MissedDeadline party action deadline _ -> do
        partyLit <- nfToFnLiteral ei party
        pure
          [ ("obligatedParty", partyLit)
          , ("obligationAction", (serializeRAction action).actionPat)
          , ("deadline", FnLitDouble $ fromRational deadline)
          ]
      -- unreachable by construction (a DeadlineMissed is anchored at a
      -- missed deadline); still a well-formed object rather than a crash
      Eval.DeclaredBreach mParty mReason _ -> do
        partyLit <- maybe (pure FnUnknown) (nfToFnLiteral ei) mParty
        reasonLit <- maybe (pure FnUnknown) (nfToFnLiteral ei) mReason
        pure [ ("obligatedParty", partyLit), ("detail", reasonLit) ]
    arrays <- blameLits "obligatedParties" blame
    pure $ FnObject $
      [ ("reason", FnLitString "deadline_missed")
      , ("eventParty", evPartyLit)
      , ("eventAction", evActionLit)
      , ("timestamp", FnLitDouble $ fromRational evTimestamp)
      ]
      <> anchorLits <> arrays
  Eval.ExplicitBreach blame -> do
    anchorLits <- case blame.anchor of
      Eval.DeclaredBreach mParty mReason _ -> do
        partyLit <- maybe (pure FnUnknown) (nfToFnLiteral ei) mParty
        reasonLit <- maybe (pure FnUnknown) (nfToFnLiteral ei) mReason
        pure [ ("party", partyLit), ("detail", reasonLit) ]
      -- unreachable by construction, as above
      Eval.MissedDeadline party action deadline _ -> do
        partyLit <- nfToFnLiteral ei party
        pure
          [ ("party", partyLit)
          , ("obligationAction", (serializeRAction action).actionPat)
          , ("deadline", FnLitDouble $ fromRational deadline)
          ]
    arrays <- blameLits "parties" blame
    pure $ FnObject $ [ ("reason", FnLitString "explicit") ] <> anchorLits <> arrays
  where
    -- the parties (under the given key), the failures, and the anchor's index
    blameLits partiesKey blame = do
      partyLits <- traverse (nfToFnLiteral ei) (Eval.blameParties blame)
      failureLits <- traverse failureLit (toList (Eval.blameList blame))
      pure $
        [ (partiesKey, FnArray partyLits)
        , ("failures", FnArray failureLits)
        , ("anchor", FnLitInt (fromIntegral (Eval.anchorIndex blame)))
        ]
        -- card S2 (condition 1): only a provisional breach carries the key
        <> [ ("provisional", FnLitBool True) | blame.provisional ]
    failureLit = \case
      Eval.MissedDeadline party action deadline _ -> do
        partyLit <- nfToFnLiteral ei party
        pure $ FnObject
          [ ("reason", FnLitString "deadline_missed")
          , ("party", partyLit)
          , ("action", (serializeRAction action).actionPat)
          , ("deadline", FnLitDouble $ fromRational deadline)
          ]
      Eval.DeclaredBreach mParty mReason _ -> do
        partyLit <- maybe (pure FnUnknown) (nfToFnLiteral ei) mParty
        reasonLit <- maybe (pure FnUnknown) (nfToFnLiteral ei) mReason
        pure $ FnObject
          [ ("reason", FnLitString "explicit")
          , ("party", partyLit)
          , ("detail", reasonLit)
          ]

-- ----------------------------------------------------------------------------
-- L4 helpers
-- ----------------------------------------------------------------------------

-- | The configuration of a session that checks the sources of a deployment
-- once they are being compiled or served ('typecheckModule' and
-- 'buildImportEnvironment'). Those sources have passed a new deploy's check,
-- which refuses an IMPORT below a § heading, or are a stored deployment that a
-- restore let through with that IMPORT ('typecheckAndEvalBundle'), so
-- 'Eval.allowImportsUnderHeadings' is set here, as 'requestEvalConfig' sets it
-- for the wrapper path ('evaluateModule'). Only the wrapper path is known to
-- need it: with it off in 'requestEvalConfig', a restored deployment compiles
-- and then fails at its first call that goes through a wrapper. The sessions
-- here take the module as it is whatever its errors, or fall back to an empty
-- environment, and no test depends on the setting in them. For a new deploy's
-- sources it changes nothing, as they hold no such IMPORT.
compiledEvalConfig :: TracePolicy -> IO Eval.EvalConfig
compiledEvalConfig policy = do
  fixedNow <- Eval.readFixedNowEnv
  cfg <- Eval.skipLedgerDisplay <$> Eval.resolveEvalConfig fixedNow policy
  pure cfg { Eval.allowImportsUnderHeadings = True }

typecheckModule :: (MonadIO m) => FilePath -> Text -> ModuleContext -> m ([Text], Maybe Rules.TypeCheckResult)
typecheckModule file input moduleContext = do
  evalConfig <- liftIO $ compiledEvalConfig apiDefaultPolicy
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

evaluateModule :: (MonadIO m) => Presumption -> FilePath -> Text -> ModuleContext -> m ([Text], Maybe [Eval.EvalDirectiveResult])
evaluateModule presumption file input moduleContext = do
  evalConfig <- liftIO $ requestEvalConfig apiDefaultPolicy presumption True
  result <- liftIO $ oneshotL4ActionAndErrorsIn bundleScope evalConfig file \nfp -> do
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
  -- The evaluator hit the allocation limit on a Shake thread, which reports
  -- an exception as a diagnostic. Raise it again here, on the calling thread,
  -- where 'withEvalLimits' answers it as the memory limit (smucclaw/l4-ide#1018).
  hit <- liftIO $ maybe (pure False) (readIORef . (.exceeded)) evalConfig.allocationLimit
  when hit $ liftIO (throwIO AllocationLimitExceeded)
  pure result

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
-- A @TYPICALLY@ default that took effect (W8) is a node of its own: its name
-- as its code, the same sentence the text trace says as its explanation, and
-- the value. A computed default shows what it did below it. The code is the
-- string the response's @presumed@ list uses for the same default ('presumedName'),
-- so a client can mark the nodes of the list by comparing strings; the wrapper's
-- own name for a field (@x (input)@) is put back to the input's.
traceToReasoning (TraceDefault p steps val) =
  Reasoning
    { exampleCode = [presumedName unInputField p]
    , explanation = [defaultEventText named, resultLine val]
    , children = [traceToReasoning (Trace Nothing steps val) | not (null steps)]
    }
  where
    path = case p.path of
      n : rest -> unInputField n : rest
      []       -> []
    named = MkPresumed { path, declaredAt = p.declaredAt, origin = p.origin, valueText = p.valueText }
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
