module Compiler (
  compileBundle,
  compileStoredBundle,
  checkStoredBundle,
  computeVersion,
  toDecl,
) where

import qualified Backend.Jl4 as Jl4
import qualified L4.IgnoredAnnotation as IA
import Backend.Jl4 (ModuleContext, buildCompiledFromShared, isOutOfScope, typecheckAndEvalBundle)
import qualified L4.Evaluate.ValueLazy as EvalEnv (Environment)
import Backend.Api (EvalBackend (..), FunctionDeclaration (..))
import Shared (sanitizeFunctionName, validateNoSanitizationCollisions)
import L4.FunctionSchema (Parameters (..), Parameter (..), typeToParameter, uncheckedParameter, declaresFromModule, typicallyToJson)
import L4.TypeCheck.Types (CheckErrorWithContext (..), CheckError (..), CheckWarning (..), Severity (..))
import L4.TypeCheck (prettyCheckErrorWithContext, severity)
import Types
import Control.Monad (forM, forM_, unless)
import Data.Either (isRight)
import qualified Crypto.Hash.SHA256 as SHA256
import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as Builder
import qualified Data.ByteString.Lazy as LBS
import Data.Aeson (toJSON)
import Data.Foldable (toList)
import Data.List (sortBy)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Maybe (listToMaybe)
import Data.Ord (comparing)
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Text.Encoding
import Data.Time (getCurrentTime)
import L4.Export (ExportedFunction (..), ExportedParam (..), expandRequired, getExportedFunctions, enrichReturnTypes, extractImplicitAssumeParams, honouredDefault, isRequiredInput)
import qualified L4.Export as Export
import qualified L4.Export.Shape as Shape
import L4.Ledger.Replay (Deployment (..))
import L4.Print (prettyTypeForDisplay)
import L4.Refusal (planDecline)
import L4.Syntax (Resolved, Declare(..), Type'(..), RawName(..), Name, LifecyclePoint, getActual, lifecyclePointNoun, lifecyclePointWords, rawName, rawNameToText)
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import Logging (Logger, logInfo, logWarn)
import Ledger (ledgerDeployment)
import qualified LSP.L4.Rules as Rules
import UndeclaredReach (CheckedFile (..), UndeclaredName, undeclaredNamesReached)
import qualified L4.API.EmbeddedLibraries as EmbeddedLibraries
import System.FilePath (normalise, takeBaseName, takeDirectory, takeExtension, takeFileName)
import Control.Applicative ((<|>))
import L4.Import.ModuleNameCase (caseVariantHint, selfImportHint, wrongEndingHint)

-- | Say, at WARN, which files of a bundle have the name of a standard library
-- module and a different text.
--
-- A bundle's own files are consulted before the stdlib, so an importer that can
-- see such a file (one beside it, or at the bundle root) gets that file where
-- the stdlib's module was meant. That is a right a bundle has, and sometimes
-- uses on purpose, but nothing else in the service says it happened: the
-- resolver reports a shadowing copy only when one is found on the filesystem
-- tiers, and the bundle's files are not. A copy of the stdlib's own text is
-- not a stand-in and is not reported.
logStdlibStandIns :: Logger -> Text -> [(FilePath, Text)] -> IO ()
logStdlibStandIns logger deployId l4Files =
  forM_ l4Files $ \(path, content) ->
    case EmbeddedLibraries.lookupEmbeddedLibrary (Text.pack (takeBaseName path)) of
      Just stdlib | stdlib /= content ->
        logWarn logger "Bundle file stands in for a standard library module"
          [ ("deploymentId", toJSON deployId)
          , ("file", toJSON path)
          , ("module", toJSON (takeBaseName path))
          ]
      _ -> pure ()

-- | Say, at WARN, which IMPORTs of a bundle resolved to nothing: the importing
-- file and the module name, under the deployment's ID.
--
-- A deployment resolves its IMPORTs against its own files and the stdlib built
-- into the service, and nothing from the host, so a module that is in neither
-- is not there for any caller. The deploy still goes through: the file
-- typechecks, and only a call that reaches something the missing module should
-- have defined fails, with a message about the identifier rather than the
-- module. Until this was logged nothing in the service said so, on a compile or
-- on a restart (ruled 2026-10-12, bench "Main Wave Rulings", card R5: a WARN
-- now, a refusal only by a later ruling).
--
-- When a module the import could have found differs from it only in capital
-- letters, the line also carries a @hint@ field, the sentence the command line
-- prints (smucclaw/l4-ide#1080). It is on the operator's log line only: the
-- deploying client does not see it. The modules it could have found are the
-- built-in stdlib's and the bundle's @.l4@ files in the two folders the
-- resolver probes for this importer: its own, and the session root, which
-- 'Jl4.typecheckAndEvalBundle' takes from the bundle's first path. The
-- importing file itself is never offered: @Foo.l4@ that writes @IMPORT foo@
-- would otherwise be told to import itself. Lookups were always exact here;
-- only the hint is new.
logUnresolvedImports :: Logger -> Text -> [FilePath] -> [(FilePath, Text)] -> IO ()
logUnresolvedImports logger deployId bundlePaths unresolved =
  forM_ unresolved $ \(path, modName) ->
    logWarn logger "Bundle IMPORT resolves to nothing: no bundle file and no built-in standard library module has this name" $
      [ ("deploymentId", toJSON deployId)
      , ("file", toJSON path)
      , ("module", toJSON modName)
      ]
      <> [ ("hint", toJSON (Text.intercalate "\n" hints))
         | let hints =
                 toList (caseVariantHint modName (EmbeddedLibraries.embeddedLibraryNames <> reachableFrom path)
                           <|> selfImportHint modName (Text.pack (takeBaseName path)))
                 <> toList (wrongEndingHint modName (otherFilesReachableFrom path))
         , not (null hints) ]
  where
    rootDir = case bundlePaths of
      (firstPath : _) -> [normalise (takeDirectory firstPath)]
      [] -> []
    reachableFrom importer =
      [ Text.pack (takeBaseName f)
      | f <- filesReachableFrom importer
      , takeExtension f == ".l4"
      ]
    -- The file names, ending included, of the bundle's other files in the same
    -- folders: where a @rates.L4@ that no IMPORT can reach is found.
    otherFilesReachableFrom importer =
      [ Text.pack (takeFileName f)
      | f <- filesReachableFrom importer
      , takeExtension f /= ".l4"
      ]
    filesReachableFrom importer =
      [ f
      | f <- bundlePaths
      , normalise f /= normalise importer
      , normalise (takeDirectory f) `elem` (normalise (takeDirectory importer) : rootDir)
      ]

-- | Compile an in-memory source map into a deployment-ready function registry.
--
-- Uses a SINGLE Shake session for the entire bundle: all files are typechecked
-- and evaluated together, so Shake automatically shares parse/typecheck/eval
-- results across the import graph. This avoids creating N independent IDE
-- sessions that redundantly re-process overlapping imports.
--
-- A new deploy comes through here, and a restart through 'compileStoredBundle'.
-- The service keeps no cache of a compiled deployment, so what it serves after
-- a restart is what a deploy of the same sources would serve, and is refused
-- for the same reasons, with one exception: a restart lets an IMPORT below a §
-- heading through (the IMPORT is not read either way; 'DeploymentLoader' logs
-- a warning for each).
compileBundle
  :: Logger
  -> Text  -- ^ deployment ID for logging
  -> Map FilePath Text
  -> IO (Either Text (Map Text ValidatedFunction, DeploymentMetadata))
compileBundle logger deployId sources =
  withoutUndeclared <$> compileBundleWith False logger deployId sources

-- | 'compileBundle' for a deployment that the service restores from its store,
-- at start-up or on first use. A deployment stored by an earlier build may
-- hold an IMPORT below a § heading, which a new deploy is refused for
-- (@import/under-heading@). Refusing it here would take away a deployment that
-- was serving, and the IMPORT was never read, so here that error is left out
-- of the check ('L4.EvaluateLazy.allowImportsUnderHeadings') and the stored
-- sources are compiled as they are.
compileStoredBundle
  :: Logger
  -> Text  -- ^ deployment ID for logging
  -> Map FilePath Text
  -> IO (Either Text (Map Text ValidatedFunction, DeploymentMetadata))
compileStoredBundle logger deployId sources =
  withoutUndeclared <$> checkStoredBundle logger deployId sources

-- | What is kept of a compile: everything but the list that 'checkStoredBundle'
-- gives.
withoutUndeclared :: Either Text (a, b, c) -> Either Text (a, b)
withoutUndeclared = fmap \ (fns, meta, _) -> (fns, meta)

-- | 'compileStoredBundle', and beside it every name that a file of the
-- deployment reads and never declares, with the functions and the contracts that
-- need it ('undeclaredNamesReached'), for @--check-store@. The list is not worked
-- out until it is read, and holds every checked module until then, so nothing
-- that keeps a deployment may keep it.
checkStoredBundle
  :: Logger
  -> Text
  -> Map FilePath Text
  -> IO (Either Text (Map Text ValidatedFunction, DeploymentMetadata, [UndeclaredName]))
checkStoredBundle = compileBundleWith True

compileBundleWith
  :: Bool  -- ^ let an IMPORT below a § heading through ('compileStoredBundle')
  -> Logger
  -> Text
  -> Map FilePath Text
  -> IO (Either Text (Map Text ValidatedFunction, DeploymentMetadata, [UndeclaredName]))
compileBundleWith allowUnderHeadings logger deployId sources = do
  let l4Files = Map.toList $ Map.filterWithKey (\k _ -> takeExtension k == ".l4") sources
  if null l4Files
    then pure $ Left "No .l4 files found in bundle"
    else do
      let moduleContext = sources
          allPaths = map fst l4Files

      logStdlibStandIns logger deployId l4Files

      -- Phase 1: Typecheck ALL files in one Shake session.
      -- Pass all paths as needing eval environments — we'll discover which have
      -- exports from the typecheck results, then only the eval envs for those
      -- files will actually be used.
      (errs, tcMap, evalMap, unresolved, ignored) <- typecheckAndEvalBundle allowUnderHeadings moduleContext allPaths
      logUnresolvedImports logger deployId (Map.keys moduleContext) unresolved

      -- Phase 2: Process typecheck results per file
      results <- forM l4Files $ \(filepath, content) ->
        case Map.lookup filepath tcMap of
          Just (Just tcResult) ->
            processTypecheckedFile logger deployId filepath content moduleContext unresolved tcResult evalMap
          _ -> do
            -- No result at all: the file did not parse, or did not get as far
            -- as being checked. The reason is in what the session reported.
            let why = [msg | (path, msg) <- errs, path == filepath]
            logWarn logger "Typecheck failed"
              [ ("deploymentId", toJSON deployId)
              , ("file", toJSON filepath)
              , ("errors", toJSON why)
              ]
            pure (filepath, Left (Text.intercalate "\n" (("Typecheck failed: " <> Text.pack filepath) : why)))

      -- An annotation line this version ignores is a warning in the editor and
      -- in `l4 check`, and here a REFUSAL. The lexer lets one through so that a
      -- file written for a newer L4 still opens in an older one; but a
      -- deployment is what the service PUBLISHES, and a misspelt `@export` is a
      -- rule that silently is not (the deploy was "applied" with no functions).
      -- The service refused every such line as a lexer error until then, and
      -- refuses the same ones still, now saying which annotation and what was
      -- probably meant. Nothing already stored can hold one, for that reason, so
      -- a restart, which comes through here too, refuses nothing it accepted.
      -- Every one is logged as well.
      forM_ ignored $ \(path, a) ->
        logWarn logger "Ignored annotation"
          [ ("deploymentId", toJSON deployId)
          , ("file", toJSON path)
          , ("message", toJSON (IA.renderIgnoredAnnotation a))
          ]
      let ignoredErrors =
            [ Text.pack path <> ":" <> IA.renderIgnoredAnnotation a
            | (path, a) <- ignored
            ]

      let allFunctionsWithFile = [ (fp, fn) | (fp, Right (fns, _, _, _)) <- results, fn <- fns ]
          allFunctions = map snd allFunctionsWithFile
          errors = [err | (_, Left err) <- results] <> ignoredErrors
          -- A refused export whose name a served export also answers to (in
          -- this file or another) is marked, so the status does not read as "this
          -- name cannot be called" when a call by it is served. Matched as
          -- 'DataPlane.requireFunction' matches a call: the exact name, or
          -- the same sanitized name.
          servedNames = Set.fromList [sanitizeFunctionName fn.fnImpl.name | fn <- allFunctions]
          refused =
            [ r { reNameServed = sanitizeFunctionName r.reName `Set.member` servedNames }
            | (_, Right (_, rs, _, _)) <- results
            , r <- rs
            ]
          -- Whether every refusal in the deployment is of a contract rule's
          -- result, a DEONTIC itself ('processTypecheckedFile').
          onlyContracts = and [c | (_, Right (_, _, c, _)) <- results]
          -- Whether the instance ledger would run the bundle as it stands,
          -- which removing an @export does not change: it runs the one .l4
          -- file that no other imports, and refuses a bundle with two such
          -- files, two that share an import name, or none
          -- ('ledgerDeployment', asked here and not copied).
          ledgerProgram = ledgerDeployment deployId "" sources
          ledgerRuns = isRight ledgerProgram
          -- The file whose contracts it runs: the one that is no import of the
          -- program it runs.
          contractFile = case ledgerProgram of
            Right program -> listToMaybe
              [path | path <- allPaths, Text.pack (takeBaseName path) `notElem` map fst program.deploymentImports]
            Left _ -> Nothing
          undeclared = undeclaredNamesReached contractFile
            [ CheckedFile
                { cfPath = path
                , cfCheck = tcResult
                , cfUndeclared = Jl4.undeclaredNamesOf moduleContext unresolved tcResult
                , cfExports = exports
                }
            | (path, Right (_, _, _, exports)) <- results
            , Just (Just tcResult) <- [Map.lookup path tcMap]
            ]

      -- Any file that failed to compile (a parse or type error) fails the
      -- whole deploy. Previously this only rejected when NO file produced
      -- functions, so a bundle with one broken file and one good file would
      -- deploy the good half and silently drop the error — and a single broken
      -- file would deploy a garbage schema built from unresolved inference
      -- variables.
      --
      -- An @export that the export check refuses is not such an error: the
      -- deploy leaves it out, serves the file's other exports, and names it in
      -- the metadata ('metaRefusedExports'). Only a deployment in which every
      -- @export is refused fails, with the reasons, because it would serve
      -- nothing (Meng, DEADWOOD, 2026-11-24). When every refusal is of a
      -- contract rule's result, a DEONTIC itself, and the ledger would run the
      -- bundle, the message adds that the instance ledger runs the contract
      -- once the @export is removed, which a deployment with no @export can
      -- do; the editor's and `l4 check`'s words for the refusal are not
      -- changed (Meng, card CLEDGER, option A, 2026-12-05). A bundle of two
      -- designs side by side, each its own root file, is not told so: its
      -- instances would be refused with 422 (review of the sync of main,
      -- 2026-12-05).
      if not (null errors)
        then pure $ Left $ Text.intercalate "\n" errors
        else if null allFunctions && not (null refused)
        then do
          logWarn logger "Deploy rejected: no @export can be deployed"
            [ ("deploymentId", toJSON deployId)
            , ("refused", toJSON [r.reName | r <- refused])
            ]
          pure $ Left $ Text.intercalate "\n" $
            [ Text.intercalate "; " (concatMap (.reReasons) rs)
            | (_, Right (_, rs@(_ : _), _, _)) <- results
            ]
            <> [ledgerHint | onlyContracts, ledgerRuns]
        else do
          let fnMap = Map.fromList [(fn.fnImpl.name, fn) | fn <- allFunctions]

          now <- getCurrentTime
          let summaries = [FunctionSummary { fsName = fn.fnImpl.name, fsDescription = fn.fnImpl.description, fsParameters = fn.fnImpl.parameters, fsReturnType = fn.fnImpl.returnType, fsReturnSchema = fn.fnImpl.returnSchema, fsSection = Nothing, fsSourceFile = Just (Text.pack fp) } | (fp, fn) <- allFunctionsWithFile]
              version = computeVersion sources
              fileEntries = buildFileEntries deployId sources summaries
              meta = DeploymentMetadata
                { metaFunctions = summaries
                , metaFiles = fileEntries
                , metaVersion = version
                , metaCreatedAt = now
                -- compileBundle has no access to the operator-supplied
                -- description or the deploy-time version counters; callers
                -- inject them from the multipart field (deploy) or persisted
                -- StoredMetadata (restart).
                , metaDescription = Nothing
                , metaServiceVersion = ""
                , metaDeploymentVersion = ""
                , metaRefusedExports = refused
                }

          unless (null allFunctions) $
            logInfo logger "Compilation complete"
              [ ("deploymentId", toJSON deployId)
              , ("functionCount", toJSON (length allFunctions))
              ]

          pure $ Right (fnMap, meta, undeclared)

-- | The sentence a deployment whose every @export is refused, each as a
-- contract rule's result, is rejected with besides the reasons, when the
-- ledger would run it (Meng, card CLEDGER, option A, 2026-12-05).
ledgerHint :: Text
ledgerHint =
  "The instance ledger runs a contract rule once its @export is removed: deploy without the @export, and name the contract in POST /deployments/{id}/instances."

-- | Process a single typechecked file: discover exports, build CompiledModules.
-- The typecheck result and evaluator import environment come from the shared
-- Shake session (not from per-file oneshot sessions).
processTypecheckedFile
  :: Logger
  -> Text  -- ^ deployment ID
  -> FilePath
  -> Text  -- ^ source content
  -> ModuleContext
  -> [(FilePath, Text)]  -- ^ The bundle's IMPORTs that resolve to nothing: (importing file, module)
  -> Rules.TypeCheckResult
  -> Map FilePath EvalEnv.Environment  -- ^ Import environments from shared session
  -> IO (FilePath, Either Text ([ValidatedFunction], [RefusedExport], Bool, [ExportedFunction]))
processTypecheckedFile logger deployId filepath content moduleContext unresolved
  tcResult@Rules.TypeCheckResult{module' = resolvedModule, environment = env, entityInfo = ei, errors = tcErrors, infos = tcInfos}
  evalMap = do
    let allExports = enrichReturnTypes ei $ getExportedFunctions resolvedModule
        -- The exports that the export check refuses, for any reason it has (an
        -- input or result that cannot cross the boundary of an @export, an
        -- ASSUME that the rule reaches and cannot be given), which the editor
        -- warns about with the same words ('Export.checkExports'). A missing
        -- type does not refuse anything.
        shapeEnv = Shape.shapeEnvFromDeclares declaredTypes ei
        exportErrs = filter Export.isRefusal (Export.checkExports shapeEnv (map (.module') (Rules.transitiveDependencies tcResult)) resolvedModule)
        declaredTypes = foldMap (Shape.moduleDeclares . (.module')) (tcResult : Rules.transitiveDependencies tcResult)
        -- The deploy publishes the exports the check does not refuse, and
        -- names each one it refuses, with the words of each refusal.
        exports = Export.withoutRefused exportErrs allExports
        reasonOf e = Text.unwords (Export.prettyExportError e)
        refusedExports =
          [ RefusedExport ef.exportName (Text.pack filepath) (map reasonOf rs) False
          | ef <- allExports
          , let rs = Export.refusalsOf exportErrs ef
          , not (null rs)
          ]
          -- A refusal of a rule that is not among the exports found (there
          -- should be none) still names it, rather than vanish.
          <> [ RefusedExport name (Text.pack filepath) reasons False
             | (name, reasons) <- Map.toList $ Map.fromListWith (flip (<>))
                 [ (rawNameToText (rawName (getActual (Export.exportErrorFunction e))), [reasonOf e])
                 | e <- exportErrs
                 , not (any (\ef -> e `elem` Export.refusalsOf exportErrs ef) allExports)
                 ]
             ]
        -- Whether every refusal is of a contract rule's result, a DEONTIC
        -- itself, and not of an input, nor of a type that holds a DEONTIC: the
        -- case the whole-rejection message points to the instance ledger for
        -- ('compileBundle'). True when nothing is refused.
        onlyContracts = all bareContract exportErrs
        bareContract = \case
          Export.ExportUnsendable _ _ Export.ExportResult Shape.UDeontic -> True
          _ -> False
        logRefused =
          unless (null refusedExports) $
            logWarn logger "Deploy leaves out an @export that cannot be deployed"
              [ ("deploymentId", toJSON deployId)
              , ("file", toJSON filepath)
              , ("refused", toJSON [r.reName | r <- refusedExports])
              , ("errors", toJSON (concatMap (.reReasons) refusedExports))
              ]
        -- The app-form spelling of "this export's input is a rule, not a value"
        -- (R-X4, 2026-09-07) is a type checker error, so the deploy names the
        -- real cause instead of falling through to the generic type-error arm
        -- below; without this the diagnostic still blocks the deploy, via
        -- blockingErrs, but is logged as "module has type errors". The arrow
        -- spelling is the export check's, and leaves the @export out
        -- ('exportErrs').
        exportFnTypeErrs =
          [ msg
          | MkCheckErrorWithContext{kind} <- tcErrors
          , Just msg <- [exportInputRefusal kind]
          ]
        exportInputRefusal = \case
          ExportAssumeArityInput fnName paramName arity -> Just $
            "An @export input must be a value, not a rule: "
              <> resolvedText fnName <> " reads " <> resolvedText paramName
              <> ", which is assumed and takes " <> Text.pack (show arity)
              <> " input(s) of its own"
          _ -> Nothing
        -- Genuine type errors that must block the deploy. We deliberately
        -- tolerate OutOfScopeError for a name an expression reads: it's
        -- repurposed by extractImplicitAssumeParams to derive implicit ASSUME
        -- parameters, so a clean model with implicit ASSUMEs legitimately
        -- carries those. A call that reaches such a name is answered with a
        -- plain error that names it and its file ('Jl4.notInScopeAnswer'). An
        -- undeclared TYPE name (the same error, with the type
        -- TYPE) is never that, and blocks. Anything else at SError severity
        -- (e.g. AmbiguousTermError, IncorrectArgsNumberApp) means the module
        -- didn't typecheck — compiling it anyway yields a garbage schema with
        -- unresolved inference variables (e.g. a return type of "res184"), which
        -- then trips the breaking-change check with a baffling message instead
        -- of surfacing the real error.
        blockingErrs =
          [ Text.intercalate " " (prettyCheckErrorWithContext e)
          | e@MkCheckErrorWithContext{kind} <- tcErrors
          , severity e == SError
          , not (isOutOfScope kind)
          ]
        -- THE JOIN / THE DEADLINE / THE ARMING written where the program has
        -- its own value of that spelling. The editor and `l4 check` warn; the
        -- service REFUSES (EVERY-EACH-QUANTIFIER-SPEC §2.6, B1a, ruled
        -- 2026-10-24), as it refuses an ignored annotation above: until
        -- 2026-10-24 that THE was an optional article, so such a module may
        -- mean the program's value, and under a HENCE the change is a
        -- different number with no error. A deployment stored before then that
        -- holds one is refused when a restart recompiles it, which is the
        -- point: its answers would have moved silently. A warning is in
        -- 'infos', not 'errors', which carries only what blocks 'success'.
        hidesNameErrs =
          [ hidesNameRefusal filepath p mr defined imported
          | MkCheckErrorWithContext{kind = CheckWarning (LifecycleNounHidesName p mr defined imported)} <- tcInfos
          ]
    if not (null exportFnTypeErrs)
      then do
        logWarn logger "Deploy rejected: an @export input is a rule, not a value"
          [ ("deploymentId", toJSON deployId)
          , ("file", toJSON filepath)
          , ("errors", toJSON exportFnTypeErrs)
          ]
        pure (filepath, Left (Text.intercalate "; " exportFnTypeErrs))
      else if not (null blockingErrs)
      then do
        logWarn logger "Deploy rejected: module has type errors"
          [ ("deploymentId", toJSON deployId)
          , ("file", toJSON filepath)
          , ("errors", toJSON blockingErrs)
          ]
        pure (filepath, Left (Text.intercalate "\n" blockingErrs))
      else if not (null hidesNameErrs)
      then do
        logWarn logger "Deploy rejected: THE before a noun hides a name"
          [ ("deploymentId", toJSON deployId)
          , ("file", toJSON filepath)
          , ("errors", toJSON hidesNameErrs)
          ]
        pure (filepath, Left (Text.intercalate "\n" hidesNameErrs))
      -- Only a module that type-checks is asked what its exports take and give
      -- back, as in the editor: on one that does not, an input or result may
      -- still be an unsolved inference variable, and the type error already
      -- says what is wrong.
      else if null exports
      then do
        logRefused
        pure (filepath, Right ([], refusedExports, onlyContracts, []))
      else do
        logRefused
        let implicitParams = extractImplicitAssumeParams tcErrors
            allDeclares = collectAllDeclares tcResult
            -- Look up the import environment from the shared session
            importEnv = Map.findWithDefault Jl4.emptyEvalEnvironment filepath evalMap

        -- Build shared context for all functions from this file.
        -- `collectAllDeclares` walks the entry file + every
        -- transitively-imported module's DECLAREs. We stash the full
        -- list on the shared context so the direct-AST evaluator
        -- ('buildModuleInfo') can resolve record parameter types that
        -- live in IMPORT'd files — e.g. the ASEAN Cosmetic Directive's
        -- `Cosmetic Product` record declared in ACD_Declarations.l4
        -- while the @export lives in ACD_Information.l4.
        let shared = Jl4.SharedModuleContext
              { Jl4.sharedModule = resolvedModule
              , Jl4.sharedEnvironment = env
              , Jl4.sharedEntityInfo = ei
              , Jl4.sharedSubstitution = tcResult.substitution
              , Jl4.sharedModuleContext = moduleContext
              , Jl4.sharedImportEnv = importEnv
              , Jl4.sharedSource = content
              , Jl4.sharedAllDeclares = Map.elems allDeclares
              , Jl4.sharedUndeclared = Jl4.undeclaredNamesOf moduleContext unresolved tcResult
              , Jl4.sharedDeclineOf = planDecline (resolvedModule : map (.module') (Rules.transitiveDependencies tcResult))
              , Jl4.sharedRefusingImports = Jl4.refusingImportsOf (map (.module') (Rules.transitiveDependencies tcResult))
              , Jl4.sharedMissingCases = Jl4.missingCasesOf tcResult
              }

        fns <- forM exports $ \export -> do
          let fnDecl = exportToFunction shapeEnv allDeclares implicitParams export
              apiDecl = toDecl fnDecl

          let collisions = validateNoSanitizationCollisions fnDecl.name fnDecl.parameters
          unless (null collisions) $ do
            let collisionMsg = Text.intercalate "\n  " collisions
            logWarn logger "Property name sanitization collision"
              [ ("deploymentId", toJSON deployId)
              , ("function", toJSON fnDecl.name)
              , ("collisions", toJSON collisions)
              ]
            error $ Text.unpack $ "Compilation failed for function '" <> fnDecl.name
              <> "': field name collision after sanitization (spaces and hyphens "
              <> "become indistinguishable in API/MCP schemas):\n  " <> collisionMsg

          let funRawName = NormalName apiDecl.name
          mCompiled <- buildCompiledFromShared shared funRawName
          case mCompiled of
            Right compiled -> do
              let runFn = Jl4.createRunFunctionFromCompiled filepath apiDecl compiled content moduleContext
              pure ValidatedFunction
                { fnImpl = fnDecl
                , fnEvaluator = Map.fromList [(JL4, runFn)]
                , fnCompiled = Just compiled
                , fnSourceText = content
                , fnModuleContext = moduleContext
                , fnDecisionQueryCache = Nothing
                }
            Left _err -> do
              -- Fallback: use original createFunction path (per-file session)
              (runFn, mComp) <- Jl4.createFunction filepath apiDecl content moduleContext
              pure ValidatedFunction
                { fnImpl = fnDecl
                , fnEvaluator = Map.fromList [(JL4, runFn)]
                , fnCompiled = mComp
                , fnSourceText = content
                , fnModuleContext = moduleContext
                , fnDecisionQueryCache = Nothing
                }

        logInfo logger "Found exports"
          [ ("deploymentId", toJSON deployId)
          , ("file", toJSON filepath)
          , ("exportCount", toJSON (length fns))
          ]
        pure (filepath, Right (fns, refusedExports, onlyContracts, exports))

-- | Convert an ExportedFunction to our Function type.
-- | What a deployment publishes for an @export: the schema of each input and
-- of the result is the shape the export check gives its type ('typeToParameter').
-- The deploy leaves out an @export the check refuses ('Export.withoutRefused'),
-- so each one it publishes has one.
exportToFunction :: Shape.ShapeEnv -> Map Text (Declare Resolved) -> [(Text, Type' Resolved)] -> ExportedFunction -> Function
exportToFunction env declares implicitParams export =
  let schemaOf ty = either (const uncheckedParameter) id (typeToParameter env ty)
      baseParams = parametersFromExport env declares export.exportParams
      -- Merge implicit params, avoiding duplicates. These are read from names
      -- the module never declared, so the export check did not look at them.
      implicitParamMap = Map.fromList
        [ (pname, (schemaOf ty) {parameterDescription = "", parameterAlias = Nothing})
        | (pname, ty) <- implicitParams
        , pname `Map.notMember` baseParams.parameterMap
        ]
      mergedParams = baseParams
        { parameterMap = baseParams.parameterMap <> implicitParamMap
        , required = baseParams.required <> Map.keys implicitParamMap
        }
      -- Structured return schema (with x-l4-type annotations on record/enum nodes).
      mReturnSchema = case export.exportReturnType of
        Just retTy -> either (const Nothing) Just (typeToParameter env retTy)
        Nothing -> Nothing
  in Function
    { name = export.exportName
    , description =
        let desc = Text.strip export.exportDescription
        in if Text.null desc then "Exported function" else desc
    , parameters = mergedParams
    , supportedEvalBackend = [JL4]
    , returnType = returnTypeDisplay export.exportReturnType
    , returnSchema = mReturnSchema
    }

-- | Build Parameters from ExportedParam list.
--
-- An input with a default a request may leave out is not @required@, and the
-- default is published as the JSON Schema @default@ keyword (W2 of
-- specs/todo/TYPICALLY-ONE-BEHAVIOUR-SPEC.md; R8's schema surface). The
-- schema describes presumption soft, the default; a @"presumption": "hard"@
-- request must supply every input.
parametersFromExport :: Shape.ShapeEnv -> Map Text (Declare Resolved) -> [ExportedParam] -> Parameters
parametersFromExport env declares params =
  MkParameters
    { parameterMap = Map.fromList [(param.paramName, paramToParameter env param) | param <- params]
    -- With every module's declarations, as for the record fields below, so
    -- that an input typed with an imported synonym for a MAYBE is optional.
    , required = [param.paramName | param <- map (expandRequired declares) params, isRequiredInput param]
    }

-- | Convert an ExportedParam to a Parameter.
paramToParameter :: Shape.ShapeEnv -> ExportedParam -> Parameter
paramToParameter env param =
  let p0 = maybe
              uncheckedParameter
              (either (const uncheckedParameter) id . typeToParameter env)
              param.paramType
  in p0
    { parameterAlias = Nothing
    , parameterDescription = Text.strip $ maybe "" id param.paramDescription
    , parameterDefault = typicallyToJson =<< honouredDefault param
    }

-- | Convert a Function to a FunctionDeclaration for the Backend.
toDecl :: Function -> FunctionDeclaration
toDecl fn =
  FunctionDeclaration
    { Backend.Api.name = fn.name
    , Backend.Api.description = fn.description
    , Backend.Api.longNames = Map.keysSet fn.parameters.parameterMap
    , Backend.Api.nameMapping = shortToLongNameMapping
    }
 where
  shortToLongNameMapping :: Map Text Text
  shortToLongNameMapping =
    Map.fromList
      [ (alias, long)
      | (long, param) <- Map.toList fn.parameters.parameterMap
      , Just alias <- [param.parameterAlias]
      ]

-- | Extract display text from a Resolved name.
resolvedText :: Resolved -> Text
resolvedText = rawNameToText . rawName . getActual

-- | Collect all DECLARE entries from a TypeCheckResult and its transitive imports.
--
-- Each module is read once ('Rules.transitiveDependencies'), in the order the
-- old recursion into @tc.dependencies@ first met it, so the left-biased union
-- keeps the same entry for a name declared twice. That recursion read a module
-- once per import path, exponentially many times in the depth of the imports
-- (smucclaw\/l4-ide#1008).
collectAllDeclares :: Rules.TypeCheckResult -> Map Text (Declare Resolved)
collectAllDeclares tc =
  foldMap (declaresFromModule . (.module')) (tc : Rules.transitiveDependencies tc)

-- | Display the return type of an exported function as a user-facing string.
-- Delegates to 'prettyTypeForDisplay' so the rendering matches exactly what the
-- LSP reports for the same type (the deploy-sidebar diff compares the two
-- strings) AND so residual inference variables render as stable type-variable
-- names rather than edit-order-dependent ids like @res184@. The previous
-- bespoke renderer collapsed @DEONTIC P A@ to just @"DEONTIC"@ and dropped the
-- @OF@ keyword for other parameterized types (e.g. @LIST NUMBER@ instead of
-- @LIST OF NUMBER@), causing spurious "return type changed" warnings on every
-- redeploy.
returnTypeDisplay :: Maybe (Type' Resolved) -> Text
returnTypeDisplay Nothing = "unknown"
returnTypeDisplay (Just ty) = prettyTypeForDisplay ty

-- | Compute SHA-256 version from sorted source contents.
computeVersion :: Map FilePath Text -> Text
computeVersion sources =
  let sorted = sortBy (comparing fst) (Map.toList sources)
      payload = LBS.toStrict $ Builder.toLazyByteString $ mconcat
        [ Builder.byteString (Text.Encoding.encodeUtf8 $ Text.pack path)
          <> Builder.word8 0
          <> Builder.byteString (Text.Encoding.encodeUtf8 content)
          <> Builder.word8 0
        | (path, content) <- sorted
        ]
      digest = SHA256.hash payload
  in Text.pack $ concatMap (\b -> let h = showHex b "" in if length h == 1 then '0':h else h) (BS.unpack digest)

showHex :: Integral a => a -> ShowS
showHex n
  | n < 16 = showChar (intToDigit (fromIntegral n))
  | otherwise = showHex (n `div` 16) . showChar (intToDigit (fromIntegral (n `mod` 16)))
 where
  intToDigit :: Int -> Char
  intToDigit i
    | i < 10 = toEnum (fromEnum '0' + i)
    | otherwise = toEnum (fromEnum 'a' + i - 10)

-- | Build file entries from the source map and function summaries.
-- Every .l4 file gets an entry; exports are populated from summaries that
-- have a matching 'fsSourceFile'.
buildFileEntries :: Text -> Map FilePath Text -> [FunctionSummary] -> [FileEntry]
buildFileEntries deployId sources summaries =
  let l4Paths = [fp | fp <- Map.keys sources, takeExtension fp == ".l4"]
      exportsByFile = Map.fromListWith (++)
        [ (sf, [fs.fsName])
        | fs <- summaries
        , Just sf <- [fs.fsSourceFile]
        ]
  in [ FileEntry
         { fePath = "/deployments/" <> deployId <> "/files/" <> Text.pack fp
         , feExports = maybe [] id (Map.lookup (Text.pack fp) exportsByFile)
         }
     | fp <- sortBy (comparing id) l4Paths
     ]

-- | Why a module whose @THE JOIN@ (or @THE DEADLINE@, @THE ARMING@) hides a
-- name of the program's own is not deployed ('LifecycleNounHidesName'): which
-- name is hidden, and that dropping THE reaches it. Renaming is offered only
-- when this module defines every such name; an imported one may be defined in
-- a file the deployer does not own.
hidesNameRefusal :: FilePath -> LifecyclePoint -> Maybe SrcRange -> [Name] -> [Name] -> Text
hidesNameRefusal filepath p mr defined imported =
  Text.pack filepath <> at <> ": " <> words' <> " here is the lifecycle position, and it hides "
    <> Text.intercalate ", " names <> ", which this module " <> whose <> "."
    <> " Write " <> noun <> " without THE to reach the program's own " <> firstName <> rename <> "."
  where
    at = maybe "" (\ r -> ":" <> Text.pack (show r.start.line) <> ":" <> Text.pack (show r.start.column)) mr
    words' = lifecyclePointWords p
    noun = lifecyclePointNoun p
    names = [ "`" <> rawNameToText (rawName n) <> "`" | n <- defined <> imported ]
    firstName = case names of
      n : _ -> n
      []    -> "`" <> noun <> "`"
    whose = case (defined, imported) of
      (_ : _, _ : _) -> "defines and imports"
      ([], _)        -> "imports"
      (_, [])        -> "defines"
    rename
      | null imported = ", or rename it to keep " <> words'
      | otherwise     = ""
