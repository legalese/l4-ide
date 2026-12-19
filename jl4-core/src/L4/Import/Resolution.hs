{-# LANGUAGE OverloadedStrings #-}
-- | Shared import resolution logic for L4.
--
-- This module provides the core import resolution algorithm that can be used
-- by both the LSP (with Shake) and WASM (pure) backends. The resolution logic
-- is parameterized over a monad and a module lookup function, allowing different
-- backends to provide their own implementations.
--
-- == Architecture
--
-- @
--                     L4.Import.Resolution
--                     (this module - pure logic)
--                              │
--              ┌───────────────┴───────────────┐
--              │                               │
--         LSP Backend                    WASM Backend
--    (Shake + filesystem)            (VFS + embedded libs)
-- @
--
-- == Usage
--
-- Backends implement 'ModuleLookup' to specify how to find module sources:
--
-- @
-- -- Pure implementation with VFS
-- pureResolver :: VFS -> ModuleLookup (Either [Text])
-- pureResolver vfs modName = pure $ vfsLookup modName vfs
--
-- -- Shake-based implementation  
-- shakeResolver :: ModuleLookup Action
-- shakeResolver modName = use GetFileContents (projectUri modName)
-- @
--
-- @since 0.1
module L4.Import.Resolution
  ( -- * Module Lookup
    ModuleLookup
    -- * URI Generation
  , moduleNameToProjectUri
  , moduleNameToCandidateUris
  , CandidateUri(..)
    -- * Import Extraction
  , extractImportNames
    -- * Resolution
  , resolveImports
  , ResolvedImport(..)
  , ImportResolutionError(..)
    -- * Type Checking with Dependencies
  , typecheckWithDependencies
  , typecheckWithDependenciesKnowing
  , typecheckWithDependenciesLocated
  , typecheckWithDependenciesKnowingLocated
  , TypeCheckWithDepsResult(..)
  ) where

import Base
import qualified Base.Text as Text
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Control.Applicative ((<|>))

import L4.Annotation (emptyAnno, rangeOf)
import L4.Import.ModuleNameCase (caseVariantHint, selfImportHint, wrongEndingHint)
import L4.Parser.SrcSpan (SrcRange)
import L4.Lexer (PError(..), PosToken, execLexer)
import L4.Syntax
import L4.Parser (buildMixfixHintRegistry, execProgramParserForMixfixHints, execProgramParserForTokensWithHints)
import qualified L4.Parser.ResolveAnnotation as Resolve
import L4.TypeCheck (doCheckProgramWithDependencies, initialCheckState, initialCheckEnv, applyFinalSubstitution)
import L4.TypeCheck.Types (CheckResult(..), CheckErrorWithContext, Substitution, Environment, EntityInfo, MixfixRegistry, InfoMap, ScopeMap, NlgMap, DescMap, SectionPaths, UntypedAssumeReaders)
import qualified L4.TypeCheck as TypeCheck
import qualified Data.List as List
import qualified L4.Utils.IntervalMap as IV

-- ----------------------------------------------------------------------------
-- Module Lookup Abstraction
-- ----------------------------------------------------------------------------

-- | Function to look up a module's source code by name.
--
-- Returns 'Nothing' if the module cannot be found.
-- The module name is without the .l4 extension (e.g., "prelude", "helper").
type ModuleLookup m = Text -> m (Maybe Text)

-- ----------------------------------------------------------------------------
-- URI Generation
-- ----------------------------------------------------------------------------

-- | A candidate URI for module resolution, with its source.
data CandidateUri = CandidateUri
  { cuUri :: NormalizedUri
  , cuSource :: Text  -- ^ Description of where this URI comes from (for error messages)
  }
  deriving stock (Eq, Show)

-- | Convert a module name to a @project:/@ URI.
--
-- This is the canonical URI scheme for VFS files:
-- @
-- moduleNameToProjectUri "helper" == "project:/helper.l4"
-- @
moduleNameToProjectUri :: Text -> NormalizedUri
moduleNameToProjectUri modName =
  toNormalizedUri $ Uri $ "project:/" <> modName <> ".l4"

-- | Generate candidate URIs for a module name.
--
-- Returns URIs in priority order:
-- 1. @project:/modName.l4@ - VFS lookup
-- 2. Relative to importing file (if base URI provided)
-- 3. Relative to root directory (if root provided)
moduleNameToCandidateUris
  :: Maybe NormalizedUri  -- ^ URI of the importing file (for relative resolution)
  -> Maybe FilePath       -- ^ Root directory (for absolute resolution)
  -> Text                 -- ^ Module name
  -> [CandidateUri]
moduleNameToCandidateUris mBaseUri mRoot modName =
  [ CandidateUri (moduleNameToProjectUri modName) "project VFS"
  ] 
  <> maybe [] relativeCandidate mBaseUri
  <> maybe [] rootCandidate mRoot
  where
    relativeCandidate _baseUri =
      -- TODO: compute relative URI from base
      []
    rootCandidate _root =
      -- TODO: compute file:// URI from root
      []

-- ----------------------------------------------------------------------------
-- Import Extraction
-- ----------------------------------------------------------------------------

-- | Extract import names from a parsed module.
--
-- Returns module names without the .l4 extension.
extractImportNames :: Module Name -> [Text]
extractImportNames = foldTopDecls extractImport
  where
    extractImport :: TopDecl Name -> [Text]
    extractImport = \case
      Import _ (MkImport _ n _) -> [rawNameToText (rawName n)]
      _ -> []

-- ----------------------------------------------------------------------------
-- Import Resolution
-- ----------------------------------------------------------------------------

-- | A successfully resolved import.
data ResolvedImport = ResolvedImport
  { riModuleName :: Text
  , riUri :: NormalizedUri
  , riSource :: Text
  , riParsed :: Module Name
  , riTypeChecked :: CheckResult
  }
  deriving stock (Generic)

-- | Errors that can occur during import resolution.
data ImportResolutionError
  = ModuleNotFound Text [Text] [Text]
    -- ^ Module name, list of places searched, and the modules whose
    -- resolution was in progress when it was missed: each one's import of
    -- this name led here, so importing any of them would be a cycle, and the
    -- not-found hint never offers one (smucclaw/l4-ide#1080)
  | ParseError Text [Text]      -- ^ Module name, parse error messages
  | CyclicImport [Text]         -- ^ Cycle of module names
  deriving stock (Eq, Show, Generic)

-- | Resolve all imports for a module, recursively.
--
-- This function:
-- 1. Extracts IMPORT statements from the parsed module
-- 2. Looks up each import using the provided lookup function
-- 3. Recursively resolves transitive imports
-- 4. Type-checks imports in dependency order
-- 5. Returns all resolved imports (including transitive)
--
-- Cycle detection prevents infinite loops. We track two collections:
-- - @inProgress@: modules currently being resolved (detecting these = cycle)
-- - @resolved@: modules already fully resolved, keyed to their resolved records
--
-- The @resolved@ map holds the actual 'ResolvedImport' records (not just names)
-- so that when a module is re-encountered we can hand back its already-computed,
-- fully-type-checked record. This matters for /diamond/ imports: in
-- @A -> {B, C} -> D@, once B has resolved D, C must still receive D's exported
-- environment. Returning @[]@ here (the old, name-set behaviour) type-checked C
-- against an empty dependency environment, silently degrading the types and
-- entities of the second sibling that A then consumed. See smucclaw/l4-ide#904.
resolveImports
  :: forall m. Monad m
  => ModuleLookup m                      -- ^ How to find module sources
  -> Set.Set Text                        -- ^ Modules currently being resolved (for cycle detection)
  -> Map.Map Text ResolvedImport         -- ^ Modules already fully resolved, keyed to their records
  -> [Text]                              -- ^ Import names to resolve
  -> m (Either ImportResolutionError [ResolvedImport])
resolveImports _lookup _inProgress _resolved [] = pure $ Right []
resolveImports lookupModule inProgress resolved (modName : rest)
  -- Already resolved - reuse its record so *siblings* inherit its environment
  | Just cached <- Map.lookup modName resolved =
      (fmap . fmap) (cached :) $ resolveImports lookupModule inProgress resolved rest
  -- Currently being resolved - cycle detected!
  | modName `Set.member` inProgress = 
      pure $ Left $ CyclicImport $ toList inProgress <> [modName]
  | otherwise = do
      -- Look up the module source
      mSource <- lookupModule modName
      case mSource of
        Nothing -> 
          pure $ Left $ ModuleNotFound modName ["embedded libraries", "project VFS"] (toList inProgress)
        
        Just source -> do
          let uri = moduleNameToProjectUri modName
          
          -- Parse the module
          case firstParse uri source of
            Left parseErrors ->
              pure $ Left $ ParseError modName $ map (.message) (toList parseErrors)
            
            Right parsedFirst@(_, firstModule) -> do
              -- Extract and resolve transitive imports first
              -- Add this module to inProgress while resolving its imports
              let transitiveImports = extractImportNames firstModule
                  newInProgress = Set.insert modName inProgress
              
              transitiveResult <- resolveImports lookupModule newInProgress resolved transitiveImports
              
              case transitiveResult of
                Left err -> pure $ Left err
                Right transitiveResolved ->
                  case parseWithImportedForms transitiveResolved uri source parsedFirst of
                    Left parseErrors ->
                      pure $ Left $ ParseError modName $ map (.message) (toList parseErrors)
                    Right (parsed, _warnings) -> do
                      -- Type-check this module with its dependencies
                      let (depState, depEnv) = combineResolvedImports uri transitiveResolved
                          updatedParsed = updateModuleImports transitiveResolved parsed
                          tcResult = doCheckProgramWithDependencies depState depEnv updatedParsed
                  
                      let thisResolved = ResolvedImport
                            { riModuleName = modName
                            , riUri = uri
                            , riSource = source
                            , riParsed = parsed
                            , riTypeChecked = tcResult
                            }
                  
                      -- This module is now fully resolved.
                      -- Register this module and everything its subtree resolved,
                      -- keyed to their records, so that later siblings inherit the
                      -- records (not just the names) via the already-resolved branch.
                      let transitiveCache = Map.fromList [ (ri.riModuleName, ri) | ri <- transitiveResolved ]
                          newResolved = Map.insert modName thisResolved (Map.union resolved transitiveCache)
                  
                      -- Continue with remaining imports (back to original inProgress)
                      restResult <- resolveImports lookupModule inProgress newResolved rest
                  
                      case restResult of
                        Left err -> pure $ Left err
                        Right restResolved ->
                          -- Return this module + transitive + rest
                          -- Deduplicate by module name (keep first occurrence)
                          let allResolved = thisResolved : transitiveResolved <> restResolved
                              seen = Set.empty :: Set.Set Text
                              deduped = deduplicateResolved seen allResolved
                          in pure $ Right deduped
  where
    deduplicateResolved :: Set.Set Text -> [ResolvedImport] -> [ResolvedImport]
    deduplicateResolved _ [] = []
    deduplicateResolved seen (ri : ris)
      | ri.riModuleName `Set.member` seen = deduplicateResolved seen ris
      | otherwise = ri : deduplicateResolved (Set.insert ri.riModuleName seen) ris

-- ----------------------------------------------------------------------------
-- Type Checking with Dependencies
-- ----------------------------------------------------------------------------

-- | Result of type-checking with resolved dependencies.
data TypeCheckWithDepsResult = TypeCheckWithDepsResult
  { tcdModule :: Module Resolved
  , tcdErrors :: [CheckErrorWithContext]
  , tcdSubstitution :: Substitution
  , tcdEnvironment :: Environment
  , tcdEntityInfo :: EntityInfo
  , tcdMixfixRegistry :: MixfixRegistry
  , tcdInfoMap :: InfoMap
  , tcdScopeMap :: ScopeMap
  , tcdNlgMap :: NlgMap
  , tcdDescMap :: DescMap
  , tcdSuccess :: Bool
  , tcdResolvedImports :: [ResolvedImport]
  , tcdUri :: NormalizedUri  -- ^ URI of the main module
  , tcdSectionPaths :: SectionPaths
    -- ^ Where each visible binding was defined, section-wise, including those
    -- reached through imports. See 'L4.TypeCheck.Types.SectionPaths'.
  , tcdImplicitReaders :: Set Unique
    -- ^ Definitions with a non-empty read-set, this module's and its imports'.
    -- See 'L4.TypeCheck.Types.CheckResult.implicitReaders'.
  , tcdUntypedAssumeReaders :: UntypedAssumeReaders
    -- ^ The names that read an @ASSUME@ with no type, this module's and its
    -- imports'. See 'L4.TypeCheck.Types.CheckResult.untypedAssumeReaders'.
  , tcdInputDefaults :: TypeCheck.InputDefaults
    -- ^ The @TYPICALLY@ defaults of this module's rules and records, and its
    -- imports'. See 'L4.TypeCheck.Types.CheckResult.inputDefaults'.
  , tcdAnnotationWarnings :: [Resolve.Warning]
    -- ^ The main module's annotation warnings, from the parser: an @\@nlg@
    -- that attaches to nothing, a lone language tag, a slot with spaces in it.
  }
  deriving stock (Generic)

-- | Type-check a module with its dependencies.
--
-- This is the main entry point for type-checking with import resolution.
-- A not-found error from it never names another module; a host that can say
-- which modules exist uses 'typecheckWithDependenciesKnowing' instead.
typecheckWithDependencies
  :: forall m. Monad m
  => ModuleLookup m     -- ^ How to find module sources
  -> NormalizedUri      -- ^ URI of the main module
  -> Text               -- ^ Source code of the main module
  -> m (Either [Text] TypeCheckWithDepsResult)
typecheckWithDependencies = typecheckWithDependenciesKnowing [] Nothing

-- | 'typecheckWithDependencies', where an import error also carries the range
-- of the main module's @IMPORT@ it belongs to, when that is known: the
-- @IMPORT@ of the module the error names, or for a cycle, of a module in it.
typecheckWithDependenciesLocated
  :: forall m. Monad m
  => ModuleLookup m     -- ^ How to find module sources
  -> NormalizedUri      -- ^ URI of the main module
  -> Text               -- ^ Source code of the main module
  -> m (Either (Maybe SrcRange, [Text]) TypeCheckWithDepsResult)
typecheckWithDependenciesLocated = typecheckWithDependenciesKnowingLocated [] Nothing

-- | 'typecheckWithDependencies', told every module name the host can see. When
-- an import is not found and one of those names differs from it only in capital
-- letters, the error says so, on a line of its own after the usual one
-- (smucclaw/l4-ide#1080). The command line, the editor, the REPL and the web
-- playground show it in the error; jl4-service puts it in the @hint@ field of
-- its operator's log line instead, which the deploying client does not see. The
-- lookup itself is unchanged: a name is found only under its exact spelling, as
-- it always was here.
--
-- A module whose resolution is in progress is never offered, because
-- importing it would be a cycle; the module being checked is not among them,
-- so a host leaves its name out of @knownNames@ itself (as
-- 'L4.API.VirtualFS.checkWithImportsAndUri' and
-- 'L4.API.VirtualFS.checkWithImportsLocated' do). The editor and the command
-- line leave out only the importing file.
--
-- When the module being checked writes its own name under other capitals
-- (@Foo@ writing @IMPORT foo@) and no other name is near, the line is
-- 'selfImportHint' instead, which says so and that a module cannot import
-- itself. Not for the same shape in a module further down: the error names
-- no file, so its "this file" would point at the module being checked.
typecheckWithDependenciesKnowing
  :: forall m. Monad m
  => [Text]             -- ^ Every module name the host can see, for the hint
  -> Maybe Text         -- ^ The name of the module being checked, if it has one
  -> ModuleLookup m     -- ^ How to find module sources
  -> NormalizedUri      -- ^ URI of the main module
  -> Text               -- ^ Source code of the main module
  -> m (Either [Text] TypeCheckWithDepsResult)
typecheckWithDependenciesKnowing knownNames ownName lookupModule uri source =
  either (Left . snd) Right <$> typecheckWithDependenciesKnowingLocated knownNames ownName lookupModule uri source

-- | The worker behind the three above: 'typecheckWithDependenciesKnowing'
-- (the case hint, smucclaw/l4-ide#1080), where an import error also carries
-- the range of the main module's @IMPORT@ it belongs to, as
-- 'typecheckWithDependenciesLocated' says. Each of the others is this one
-- told less or reporting less, so no entry point can miss the hint or the
-- range by calling another.
typecheckWithDependenciesKnowingLocated
  :: forall m. Monad m
  => [Text]             -- ^ Every module name the host can see, for the hint
  -> Maybe Text         -- ^ The name of the module being checked, if it has one
  -> ModuleLookup m     -- ^ How to find module sources
  -> NormalizedUri      -- ^ URI of the main module
  -> Text               -- ^ Source code of the main module
  -> m (Either (Maybe SrcRange, [Text]) TypeCheckWithDepsResult)
typecheckWithDependenciesKnowingLocated knownNames ownName lookupModule uri source = do
  -- Parse the main module
  case firstParse uri source of
    Left parseErrors ->
      pure $ Left (Nothing, map (.message) (toList parseErrors))
    
    Right parsedFirst@(_, firstModule) -> do
      -- Extract and resolve imports
      let importNames = extractImportNames firstModule
          importRanges = foldTopDecls importRange firstModule
          importRange = \case
            Import _ (MkImport a n _) -> [(rawNameToText (rawName n), rangeOf a)]
            _ -> []
          rangeOfImportOf names = case [ r | (n, Just r) <- importRanges, n `elem` names ] of
            r : _ -> Just r
            [] -> Nothing
      
      importResult <- resolveImports lookupModule Set.empty Map.empty importNames
      
      case importResult of
        Left (ModuleNotFound modName searched importing) ->
          let reachable = filter (`notElem` importing) knownNames
              -- The capitals line, or the line for the file whose name is the
              -- module's own, then the line for a file that no IMPORT can reach.
              hints = toList (caseVariantHint modName reachable
                                <|> (if null importing then selfImportHint modName =<< ownName else Nothing))
                        <> toList (wrongEndingHint modName reachable)
          in pure $ Left
            ( rangeOfImportOf [modName]
            , [ "Module not found: " <> modName <> " (searched: " <> Text.intercalate ", " searched <> ")"
                  <> foldMap ("\n" <>) hints
              ]
            )
        Left (ParseError modName errs) ->
          pure $ Left (rangeOfImportOf [modName], ("Parse error in " <> modName <> ":") : errs)
        Left (CyclicImport cycleModules) ->
          pure $ Left (rangeOfImportOf cycleModules, ["Cyclic import detected: " <> Text.intercalate " -> " cycleModules])
        
        Right resolvedImports ->
          case parseWithImportedForms resolvedImports uri source parsedFirst of
            Left parseErrors ->
              pure $ Left (Nothing, map (.message) (toList parseErrors))
            Right (parsed, annotationWarnings) -> do
              -- Combine environments from imports
              let (initState, initEnv) = combineResolvedImports uri resolvedImports
                  updatedParsed = updateModuleImports resolvedImports parsed
                  result = doCheckProgramWithDependencies initState initEnv updatedParsed
          
              pure $ Right TypeCheckWithDepsResult
                { tcdModule = result.program
                , tcdErrors = result.errors
                , tcdSubstitution = result.substitution
                , tcdEnvironment = result.environment
                -- Zonk so callers see resolved types (e.g. a return type of DATE,
                -- not the raw inference variable it was unified through). The Shake
                -- typecheck rule and per-import resolution already do this; doing it
                -- here keeps the public checkWithImports result consistent.
                , tcdEntityInfo = applyFinalSubstitution result.substitution uri result.entityInfo
                , tcdMixfixRegistry = result.mixfixRegistry
                , tcdInfoMap = result.infoMap
                , tcdScopeMap = result.scopeMap
                , tcdNlgMap = result.nlgMap
                , tcdDescMap = result.descMap
                -- Success is decided by severity, as the Shake typecheck rule
                -- decides it: only an SError blocks. Infos (#CHECK) and warnings
                -- (exhaustiveness, the ASSUME deprecation) leave the module
                -- successful. Keying this on "no diagnostics at all" made a
                -- warning-bearing module unsuccessful through this API alone.
                , tcdSuccess = not (any ((== TypeCheck.SError) . TypeCheck.severity) result.errors)
                , tcdResolvedImports = resolvedImports
                , tcdUri = uri
                , tcdSectionPaths = result.sectionPaths
                , tcdImplicitReaders = result.implicitReaders
                , tcdUntypedAssumeReaders = result.untypedAssumeReaders
                , tcdInputDefaults = result.inputDefaults
                , tcdAnnotationWarnings = annotationWarnings
                }

-- ----------------------------------------------------------------------------
-- Internal Helpers
-- ----------------------------------------------------------------------------

-- | A module's first parse, which its imports and its rules' forms are read
-- from before the parser knows any forms ('execProgramParserForMixfixHints'),
-- and the module's tokens.
firstParse :: NormalizedUri -> Text -> Either (NonEmpty PError) ([PosToken], Module Name)
firstParse uri source = do
  ts <- execLexer uri source
  (ts,) <$> execProgramParserForMixfixHints uri source ts

-- | A module parsed with the forms of its own rules and of the rules of every
-- module it imports, as the language server parses it (its
-- @GetMixfixRegistry@ rule). A call to an imported rule then parses here as it
-- does there: a parser that knows some forms takes only their words as
-- keywords, so without the imported ones it would not.
parseWithImportedForms :: [ResolvedImport] -> NormalizedUri -> Text -> ([PosToken], Module Name) -> Either (NonEmpty PError) (Module Name, [Resolve.Warning])
parseWithImportedForms imports uri source (ts, firstModule) =
  execProgramParserForTokensWithHints hints uri source ts
  where
    hints = buildMixfixHintRegistry firstModule <> foldMap (buildMixfixHintRegistry . (.riParsed)) imports

-- | Combine resolved imports into initial CheckState and CheckEnv.
combineResolvedImports :: NormalizedUri -> [ResolvedImport] -> (TypeCheck.CheckState, TypeCheck.CheckEnv)
combineResolvedImports uri imports =
  let
    baseState = initialCheckState
    baseEnv = initialCheckEnv uri
    
    (finalState, finalEnv) = List.foldl' combineOne (baseState, baseEnv) imports
  in
    -- Clear substitution to avoid leaking inference variables
    ( TypeCheck.MkCheckState
        { TypeCheck.substitution = Map.empty
        , TypeCheck.supply = finalState.supply
        , TypeCheck.infoMap = finalState.infoMap
        , TypeCheck.nlgMap = finalState.nlgMap
        , TypeCheck.scopeMap = finalState.scopeMap
        , TypeCheck.descMap = finalState.descMap
        , TypeCheck.constBodies = finalState.constBodies
        , TypeCheck.sectionPaths = finalState.sectionPaths
        , TypeCheck.deferredChoices = 0
        , TypeCheck.plural = False
        , TypeCheck.bindLog = []
        , TypeCheck.bindLogLen = 0
        , TypeCheck.overloadedCallees = Map.empty
        }
    , finalEnv
    )
  where
    combineOne 
      :: (TypeCheck.CheckState, TypeCheck.CheckEnv) 
      -> ResolvedImport 
      -> (TypeCheck.CheckState, TypeCheck.CheckEnv)
    combineOne (accState, accEnv) ri =
      let r = ri.riTypeChecked
          -- IMPORTANT: Apply the substitution to entityInfo to resolve type variables
          -- BEFORE merging ('unionImportedCheckEnv' requires zonked input). Without
          -- this, types like 'r25' would leak instead of being resolved to their
          -- actual types (e.g., NUMBER). This matches what the native LSP does in
          -- LSP.L4.Rules when combining TypeCheckResult dependencies (there the
          -- entityInfo is already zonked when stored into the TypeCheckResult).
          resolvedEntityInfo = applyFinalSubstitution r.substitution ri.riUri r.entityInfo
      in ( TypeCheck.MkCheckState
             { TypeCheck.substitution = r.substitution
             , TypeCheck.supply = accState.supply
             , TypeCheck.infoMap = IV.empty
             , TypeCheck.nlgMap = IV.empty
             , TypeCheck.scopeMap = IV.empty
             , TypeCheck.descMap = IV.empty
             , TypeCheck.constBodies = accState.constBodies
               -- Carry the dependency's section paths across the boundary, so
               -- that an imported name can be named under the section that
               -- defines it. 'Unique' embeds its module, so the two maps have
               -- disjoint keys and the union is order-independent. This does
               -- NOT reopen cross-module overload resolution: both proximity
               -- readers check the module URI before consulting the map, so an
               -- imported 'Unique' is still never ranked (spec §5.5, FIX C).
             , TypeCheck.sectionPaths = Map.union accState.sectionPaths r.sectionPaths
             , TypeCheck.deferredChoices = 0
             , TypeCheck.plural = False
             , TypeCheck.bindLog = []
             , TypeCheck.bindLogLen = 0
             , TypeCheck.overloadedCallees = Map.empty
             }
         , TypeCheck.unionImportedCheckEnv accEnv r.environment resolvedEntityInfo r.mixfixRegistry r.implicitReaders r.inputDefaults r.untypedAssumeReaders
         )

-- | Update a module's import declarations with resolved URIs.
updateModuleImports :: [ResolvedImport] -> Module Name -> Module Name
updateModuleImports imports = overImports (updateImport importMapping)
  where
    importMapping :: [(Name, NormalizedUri)]
    importMapping =
      [ (MkName emptyAnno (NormalName ri.riModuleName), ri.riUri)
      | ri <- imports
      ]
