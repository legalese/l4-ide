{-# LANGUAGE TypeFamilies #-}
{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE RecordWildCards #-}

module LSP.L4.Rules where

import Base hiding (use)
import L4.Annotation
import L4.Citations
import qualified L4.Evaluate.ValueLazy as EvaluateLazy
import qualified L4.EvaluateLazy as EvaluateLazy
import qualified L4.Diagnostic as Diagnostic
import qualified L4.ExactPrint as ExactPrint
import qualified L4.Export as Export
import qualified L4.Export.Shape as Shape
import L4.FindReferences (ReferenceMapping(..), singletonReferenceMapping)
import L4.Lexer (PError, PosToken)
import qualified L4.Lexer as Lexer
import qualified L4.Parser as Parser
import L4.Parser.AnnotationWarning (annotationWarningCode, annotationWarningMessage, annotationWarningSpan)
import qualified L4.Parser.ResolveAnnotation as Resolve
import L4.Parser.SrcSpan
import L4.Syntax
import L4.TracePolicy (cliDefaultPolicy)
import L4.TypeCheck (CheckErrorWithContext (..), CheckResult (..), Substitution, applyFinalSubstitution, toResolved)
import qualified L4.TypeCheck as TypeCheck
import qualified L4.Lint.AndOrDepth as Lint

import Control.Applicative
import Control.Monad.Trans.Maybe
import Data.Hashable (Hashable)
import Data.Monoid (Ap (..))
import qualified Data.Map.Strict as Map
import qualified Data.Maybe as Maybe
import qualified Base.Text as Text
import qualified Data.Text.Mixed.Rope as Rope
import System.FilePath
import L4.Utils.IntervalMap (IntervalMap)
import Development.IDE.Graph
import LSP.Core.PositionMapping
import LSP.Core.RuleTypes
import LSP.Core.Shake hiding (Log)
import qualified LSP.Core.Shake as Shake
import LSP.Core.Types.Diagnostics
import LSP.L4.SemanticTokens
import LSP.Logger
import LSP.SemanticTokens
import Language.LSP.Protocol.Types
import qualified Language.LSP.Protocol.Types as LSP

import qualified Data.ByteString as BS
import qualified Data.List as List
import UnliftIO
import qualified Data.Set as Set
import qualified Data.Text.Encoding as TextEncoding
import System.Directory
import System.Environment (getExecutablePath, lookupEnv)
import qualified L4.API.EmbeddedLibraries as EmbeddedLibraries
import qualified L4.Utils.IntervalMap as IV

type instance RuleResult GetLexTokens = ([PosToken], Text)
data GetLexTokens = GetLexTokens
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

type instance RuleResult GetParsedAst = Module Name
data GetParsedAst = GetParsedAst
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

type instance RuleResult GetReverseDependencies = [NormalizedUri]
data GetReverseDependencies = GetReverseDependenciesNoCallStack
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

pattern GetReverseDependencies :: WithCallStack GetReverseDependencies
pattern GetReverseDependencies = AttachCallStack [] GetReverseDependenciesNoCallStack

type instance RuleResult ListRootDirectory = [NormalizedUri]
data ListRootDirectory = ListRootDirectory
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

type instance RuleResult ListOwnDirectory = [NormalizedUri]
data ListOwnDirectory = ListOwnDirectory
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

data ImportResult
  = MkImportResult
  { importName :: Name
  , importRange :: Maybe SrcRange
  , moduleUri :: NormalizedUri
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

type instance RuleResult GetImports = [ImportResult]
data GetImports = GetImports
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

-- | The modules a file imports, each with the range of its @IMPORT@, from a
-- first parse that needs no mixfix hints. Unlike 'GetImports', whose full parse
-- needs the hints of every imported module, this has an answer for a file in an
-- import cycle. An @IMPORT@ that resolves to no module is left out.
type instance RuleResult GetImportEdges = [(Maybe SrcRange, NormalizedUri)]
data GetImportEdges = GetImportEdges
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

type instance RuleResult GetMixfixRegistry = Parser.MixfixHintRegistry
data GetMixfixRegistry = GetMixfixRegistry
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

-- | Each of a module's direct imports with its typecheck, 'Nothing' when it
-- has none (it does not parse, it is in an import cycle, or it resolves to the
-- importing file, which is not checked). Keyed by file alone: see
-- 'CheckModule'.
type instance RuleResult GetTypeCheckDependencies = [(ImportResult, Maybe TypeCheckResult)]
data GetTypeCheckDependencies = GetTypeCheckDependencies
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

-- | The entry point callers use. Its key still carries a call stack (callers
-- construct it as 'TypeCheck', i.e. with an empty one), but the rule ignores
-- the stack and reads 'CheckModule', so every path to a module shares one
-- typecheck.
type instance RuleResult TypeCheck = TypeCheckResult
data TypeCheck = TypeCheckNoCallstack
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

pattern TypeCheck :: WithCallStack TypeCheck
pattern TypeCheck = AttachCallStack [] TypeCheckNoCallstack

-- | Typecheck one module, keyed by its file alone: the per-file memo behind
-- 'TypeCheck' (smucclaw\/l4-ide#1008).
--
-- Imports recurse through this key, never through 'TypeCheck'. Until #1008 they
-- recursed through 'TypeCheck' with the importer pushed onto the call stack,
-- and since the stack is part of the key, a module was typechecked once per
-- import PATH rather than once per file: under @l4 check@, 2^(n-2) times for
-- the bottom module of n modules that each import every earlier one. Shake's
-- own value store is the memo table, so a module reached a second way reuses
-- the first result, and an edit to the file invalidates it exactly as it
-- invalidates any other rule.
--
-- The name is part of the output. A file's diagnostics are stored in groups
-- named by the 'Show' of the rule key that produced them, and printed and
-- published in the order of those names ('setStageDiagnostics',
-- 'getDiagnosticsFromStore'). The typechecker's group used to be named
-- @AttachCallStack {...}@, which sorts ahead of @EvaluateLazy@ and of every
-- @Get...@ rule. A name that sorts the same keeps a type error printed ahead
-- of the parser's warnings and the evaluator's results, as before; named
-- @TypeCheckFile@, it reordered the goldens of
-- @not-ok/tc/fixity-no-leak.l4@ and @not-ok/import/unresolved-referenced.l4@.
--
-- Nothing is lost by dropping the stack from the recursion. Apart from passing
-- it on, the only thing that read it was the cycle check in
-- 'defineWithCallStack', and an import cycle never reaches that check: no rule
-- follows an import that leads back to its file ('importsThatDoNotLeadBack').
-- The message on the IMPORT that names the files of the ring follows
-- 'GetImportEdges' ('firstImportCycleFrom'), which reads no typecheck and no
-- call stack.
--
-- A module on a ring has no typecheck ('onImportRing'), like a module that does
-- not parse. It would have to be checked with an import left out, and a result
-- like that is not one to act on: a name from the module left out reads as
-- undefined, which @jl4-service@ takes for an input the caller must supply.
--
-- What this rule says about an import ('importsOk', and the messages on the
-- IMPORT lines) is computed from that import's own 'CheckModule' result, which
-- this rule depends on, so an edit to an imported file recomputes it here too.
type instance RuleResult CheckModule = TypeCheckResult
data CheckModule = CheckModule
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

type instance RuleResult SuccessfulTypeCheck = TypeCheckResult
data SuccessfulTypeCheck = SuccessfulTypeCheck
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

-- | The problems with the @\@export@s of a file ("L4.Export".'Export.checkExports'),
-- published as diagnostics with the source @\"export\"@. This is not part of
-- 'TypeCheck': an error of the type check stops the file from evaluating, and a
-- refused @\@export@ is no reason to stop evaluating the contract rules next to
-- it. The editor's Deploy button is blocked by these all the same
-- ("LSP.L4.BlockingErrors"). A file that does not type-check has none.
type instance RuleResult ExportCheck = [Export.ExportError]
data ExportCheck = ExportCheck
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

data TypeCheckResult = TypeCheckResult
  { module' :: Module  Resolved
  , substitution :: Substitution
  , infoMap :: TypeCheck.InfoMap
  , nlgMap :: TypeCheck.NlgMap
  , scopeMap :: TypeCheck.ScopeMap
  , descMap :: TypeCheck.DescMap
  , success :: Bool
  , environment :: TypeCheck.Environment
  , entityInfo :: TypeCheck.EntityInfo
  , infos :: [TypeCheck.CheckErrorWithContext]  -- ^ Non-fatal diagnostics ('SInfo' and 'SWarn'); don't block 'success'
  , errors :: [TypeCheck.CheckErrorWithContext]  -- ^ Actual errors ('SError' only, e.g. OutOfScopeError) for implicit ASSUME extraction
  , dependencies :: [TypeCheckResult]
    -- ^ Every module this one reaches through IMPORT, transitively and ONCE
    -- each: the direct imports first, in import order, then the rest in the
    -- order the old per-path tree first met them ('closeDependencies'). Each
    -- entry carries its own closure, so walking it recursively visits a module
    -- once per path; use 'transitiveDependencies' for a walk. An import with
    -- no typecheck is not in it; 'importsOk' is what records one.
  , importsOk :: Bool
  -- ^ Every module this one imports, transitively, was found and typechecks.
  -- 'success' doesn't depend on it: a module checks against what its imports
  -- did provide.
  , importsEvaluable :: Bool
  -- ^ Every module this one imports, transitively, was found, typechecks, and
  -- is not in a ring of imports; except that an @IMPORT@ that finds no module
  -- does not count, in this module or in one it imports. Such an @IMPORT@ has
  -- an error of its own (@import/module-not-found@) and does not stop the
  -- module that has it from being evaluated ('evaluable'), nor a module that
  -- imports that one, though the latter has the error "imports a module with
  -- errors" on its @IMPORT@, as before.
  , mixfixRegistry :: TypeCheck.MixfixRegistry
  }
  deriving stock (Generic)

-- | instance that doesn't force the intervalmaps because they're very large and their values are sometimes expensive
--
-- Nor does it force INTO 'dependencies': only the list's spine and each entry
-- to weak head normal form. Every entry is the result of the 'CheckModule'
-- rule for that module, which 'defineEarlyCutoff'' already forced to normal
-- form when the rule produced it. Forcing it again only re-walks it, and since
-- each entry carries its own closure, @rnf dependencies@ walked the import
-- graph as a tree: about 2^k entries for the k-th module of a plain chain
-- (smucclaw\/l4-ide#1008, where that walk was most of the CPU time).
instance NFData TypeCheckResult where
  rnf TypeCheckResult {..} =
    rnf module'
    `seq` rnf substitution
    `seq` infoMap
    `seq` nlgMap
    `seq` scopeMap
    `seq` descMap
    `seq` rnf success
    `seq` rnf importsOk
    `seq` rnf importsEvaluable
    `seq` rnf environment
    `seq` rnf entityInfo
    `seq` rnf infos
    `seq` rnf errors
    `seq` foldr seq () dependencies
    `seq` rnf mixfixRegistry

-- | The module a result belongs to.
moduleUriOf :: TypeCheckResult -> NormalizedUri
moduleUriOf tc = case tc.module' of MkModule _ u _ -> u

-- | Whether a module's directives are evaluated: it typechecked, and so did
-- every module it imports, directly or not ('importsEvaluable': an @IMPORT@
-- that finds no module, in the module or in one it imports, is reported on
-- that @IMPORT@, and does not stop any of them being evaluated).
--
-- A module whose import has errors still typechecks against what that import
-- did provide ('success' does not depend on 'importsOk'). The import itself is
-- not evaluated ('GetLazyEvaluationDependenciesFile' needs its
-- 'SuccessfulTypeCheck', and leaves it out of the heap), so a name it supplied
-- is not in scope at run time, and every directive that read one answered with
-- an internal error that buried the error in the import
-- (smucclaw/l4-ide#1025). So such a module is not evaluated, as a module with
-- errors of its own is not: 'EvaluateLazy' has no result for it, and the
-- commands that evaluate on top of its imports' heaps ('useEvaluableTypeCheck')
-- refuse it as they refuse a module that does not typecheck (decided by Claude
-- 2026-11-25, pending Meng's review).
--
-- 'GetLazyEvaluationDependenciesFile' is left as it was, and still builds such
-- a module's heap without the import: jl4-service builds a deployed file's
-- environment from it, and reads the results of the call it wraps from it
-- ("Backend.Jl4".evaluateModule).
evaluable :: TypeCheckResult -> Bool
evaluable tc = tc.success && tc.importsEvaluable

-- | The 'SuccessfulTypeCheck' of a module that is 'evaluable', and 'Nothing'
-- for any other.
useEvaluableTypeCheck :: NormalizedUri -> Action (Maybe TypeCheckResult)
useEvaluableTypeCheck uri = (>>= \ tc -> if evaluable tc then Just tc else Nothing) <$> use SuccessfulTypeCheck uri

-- | The 'dependencies' of a module whose direct imports typechecked to these:
-- the imports, then each one's own closure, keeping only the first entry for
-- each module.
--
-- That is exactly the old list (@direct <> foldMap (.dependencies) direct@)
-- with its later duplicates removed, because each import's own list was
-- built the same way: removing later duplicates from a piece of a list never
-- changes which entry of the whole is first. The old list held a module once
-- per import path, and every one of them was forced and walked.
closeDependencies :: [TypeCheckResult] -> [TypeCheckResult]
closeDependencies direct = go Set.empty (direct <> foldMap (.dependencies) direct)
 where
  go _ [] = []
  go seen (d : ds)
    | moduleUriOf d `Set.member` seen = go seen ds
    | otherwise = d : go (Set.insert (moduleUriOf d) seen) ds

-- | Every module a result reaches through IMPORT, once each, in the order a
-- depth-first pre-order walk of the import tree first meets it.
--
-- This is the order the CLI's recursive walks over 'dependencies' produced
-- (@concatMap (\\d -> d : go d.dependencies)@) with the repeats dropped, but it
-- visits each module once. Those walks recursed into lists that are already
-- transitive, so they visited a module once per path; a later duplicate is
-- always a module whose own walk has finished, so dropping it drops only
-- repeats.
transitiveDependencies :: TypeCheckResult -> [TypeCheckResult]
transitiveDependencies root = snd (walk (Set.singleton (moduleUriOf root)) root.dependencies)
 where
  walk seen [] = (seen, [])
  walk seen (d : ds)
    | moduleUriOf d `Set.member` seen = walk seen ds
    | otherwise =
        let (seen', fromD) = walk (Set.insert (moduleUriOf d) seen) d.dependencies
            (seen'', fromDs) = walk seen' ds
        in  (seen'', d : fromD <> fromDs)

type instance RuleResult EvaluateLazy = [EvaluateLazy.EvalDirectiveResult]
data EvaluateLazy = EvaluateLazy
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

-- | The entry point callers use, always wrapped in 'AttachCallStack'. The rule
-- ignores the stack and reads 'GetLazyEvaluationDependenciesFile'.
type instance RuleResult GetLazyEvaluationDependencies = (EvaluateLazy.Environment, [EvaluateLazy.EvalDirectiveResult])
data GetLazyEvaluationDependencies = GetLazyEvaluationDependencies
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

-- | A module's evaluated heap on top of its imports', and its own directives'
-- results, keyed by file alone: the per-file memo behind
-- 'GetLazyEvaluationDependencies', as 'CheckModule' is behind 'TypeCheck'.
type instance RuleResult GetLazyEvaluationDependenciesFile = (EvaluateLazy.Environment, [EvaluateLazy.EvalDirectiveResult])
data GetLazyEvaluationDependenciesFile = GetLazyEvaluationDependenciesFile
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

type instance RuleResult LexerSemanticTokens = [SemanticToken]
data LexerSemanticTokens = LexerSemanticTokens
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

type instance RuleResult ParserSemanticTokens = [SemanticToken]
data ParserSemanticTokens = ParserSemanticTokens
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

type instance RuleResult TypeCheckedSemanticTokens = [SemanticToken]
data TypeCheckedSemanticTokens = TypeCheckedSemanticTokens
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

type instance RuleResult GetSemanticTokens = [SemanticToken]
data GetSemanticTokens = GetSemanticTokens
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

type instance RuleResult GetRelSemanticTokens = [UInt]
data GetRelSemanticTokens = GetRelSemanticTokens
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

-- TODO:
-- in future we want to have SrcPos |-> Uri s.t. we can resolve
-- relative locations based on the scope, i.e. if we have
-- DECLARE foo <<british nationality act>>
--   IF bar <<sec. 3>>
-- then this should assemble the uri into one link based on
-- an uri scheme described in the original file
type instance RuleResult ResolveReferenceAnnotations = IntervalMap SrcPos (NormalizedUri, Int, Maybe Text)
data ResolveReferenceAnnotations = ResolveReferenceAnnotations
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

type instance RuleResult GetReferences = ReferenceMapping
data GetReferences = GetReferences
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

type instance RuleResult ExactPrint = Text
data ExactPrint = ExactPrint
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

-- Note: ReferenceMapping, singletonReferenceMapping, and lookupReference
-- are imported from L4.FindReferences (shared with WASM mode)

data Log
  = ShakeLog Shake.Log
  | LogTraverseAnnoError !Text !TraverseAnnoError
  | LogRelSemanticTokenError !Text
  | LogSemanticTokens !Text [SemanticToken]
  | LogImportResolution !Text

instance Pretty Log where
  pretty = \ case
    ShakeLog msg -> pretty msg
    LogTraverseAnnoError herald msg -> pretty herald <> ":" <+> pretty (prettyTraverseAnnoError msg)
    LogRelSemanticTokenError msg -> "Semantic Token " <+> pretty msg
    LogSemanticTokens herald toks ->
      "Semantic Tokens of" <+> pretty herald <> line <> indent 2 (vcat (fmap prettyToken toks))
      where
        prettyToken :: SemanticToken -> Doc ann
        prettyToken s =
          pretty s.start._line <> ":" <> pretty s.start._character <> "-"
            <> pretty (s.start._character + s.length)
            <+> pretty s.category
    LogImportResolution msg -> "[Import Resolution]" <+> pretty msg

-- | Which tiers of the library ladder an import may fall through to once the
-- in-memory (VFS) tier has missed. See 'resolveLibrary'.
data LibraryScope
  = AmbientLibraries
    -- ^ The whole ladder: @$JL4_LIBRARY_PATH@, the project root, the importing
    -- file's directory, the embedded stdlib, the per-user XDG store and the
    -- editor extension's bundle. The CLI, the REPL and the language server run
    -- on a person's own machine, where the project directory, the environment
    -- and their own stores are theirs to use.
  | EmbeddedStdlibOnly
    -- ^ The stdlib built into this binary, and nothing else: no environment
    -- variable, no working directory, no per-user store, no extension bundle.
    -- For a host that serves bundles somebody else uploaded. The bundle's own
    -- files sit in the VFS tier, which is consulted first, so what is left for
    -- the ladder to find is the stdlib; and a file that happens to sit in the
    -- host's working directory, or a library directory an operator exported,
    -- must not be able to replace it for every deployment (jl4-service).
    -- Ruled 2026-10-12: a deployment resolves its own files and the built-in
    -- stdlib, nothing from the host; an IMPORT that resolves to nothing is logged
    -- at WARN when a bundle is compiled or rebuilt after a restart, and refused
    -- only if a later ruling says so.
  deriving stock (Eq, Show)

-- | One candidate source for a bare-module-name import.
data LibraryCandidate
  = FileCandidate !Text !FilePath
    -- ^ label (for logs) and filesystem path to probe
  | EmbeddedCandidate
    -- ^ the stdlib copy compiled into this binary ('L4.API.EmbeddedLibraries').
    -- NOTE: the embed is read when GHC compiles "L4.API.EmbeddedLibraries", so
    -- a binary keeps the copy it was built with until it is rebuilt (an edit
    -- to a library makes the next @cabal build@ re-embed it; a new library is
    -- embedded once its name is listed there; see
    -- @L4.API.EmbeddedLibraries.TH@). When developing the stdlib itself, pin
    -- @JL4_LIBRARY_PATH@ at your worktree's @jl4-core/libraries@ (see
    -- @jl4-core/libraries/README.md@).
  deriving stock (Eq, Show)

candidateDisplay :: LibraryCandidate -> Text
candidateDisplay = \case
  FileCandidate lbl p -> lbl <> ": " <> Text.pack p
  EmbeddedCandidate   -> "embedded stdlib (compiled into this binary)"

-- | Result of library resolution over the filesystem + embedded tiers.
data LibraryResolution = LibraryResolution
  { winner          :: !(Maybe (Int, LibraryCandidate))
    -- ^ first existing candidate (1-based index into 'candidates'), if any
  , existing        :: ![(Int, LibraryCandidate)]
    -- ^ /every/ candidate that exists, in precedence order — kept so callers
    -- can detect when a lower-priority copy is being shadowed (spec Option E)
  , candidates      :: ![LibraryCandidate]  -- ^ full ordered list probed
  , searchedPaths   :: ![FilePath]          -- ^ filesystem paths probed (for the not-found diagnostic)
  , hasExplicitPath :: !Bool
    -- ^ True if JL4_LIBRARY_PATH is set (embedded copy not consulted). Always
    -- False under 'EmbeddedStdlibOnly', which does not read the variable.
  }

-- | Resolve a library module across the filesystem and the embedded stdlib.
-- Candidates are probed in order of priority (first existing wins):
--
--   1. JL4_LIBRARY_PATH environment variable (user/operator override)
--   2. Root directory (project-local)
--   3. Relative to importing file
--   4. Embedded stdlib compiled into this binary
--   5. XDG data directory (~/.local/share/jl4/libraries/)
--   6. Bundled with VSCode extension (../../libraries from executable)
--
-- The project-scoped tiers (1–3) rank above the embedded copy so intentional
-- overrides keep working; the ambient machine-global tiers (5–6) rank /below/
-- it so a stray XDG symlink or stale bundle can no longer silently shadow the
-- stdlib the binary was built with (Option B′, specs/as-built/import-resolution.md).
-- The ambient tiers still matter for modules the embed does not carry — e.g. a
-- bundle shipping extra libraries.
--
-- When JL4_LIBRARY_PATH is set, the embedded copy is not consulted at all —
-- the operator has taken explicit control of the library store.
--
-- Under 'EmbeddedStdlibOnly' the ladder is the embedded copy alone, whatever the
-- environment and the working directory hold.
resolveLibrary :: LibraryScope -> FilePath -> Maybe NormalizedFilePath -> String -> IO LibraryResolution
resolveLibrary EmbeddedStdlibOnly _rootDirectory _mImportingFile modName =
  pure LibraryResolution
    { winner = Maybe.listToMaybe present
    , existing = present
    , candidates = [EmbeddedCandidate]
    , searchedPaths = []
    , hasExplicitPath = False
    }
  where
    present = [ (1, EmbeddedCandidate)
              | Maybe.isJust (EmbeddedLibraries.lookupEmbeddedLibrary (Text.pack modName)) ]
resolveLibrary AmbientLibraries rootDirectory mImportingFile modName = do
  mEnvPath <- lookupEnv "JL4_LIBRARY_PATH"
  xdgDataDir <- getXdgDirectory XdgData "jl4"
  exePath <- getExecutablePath

  let hasExplicit = Maybe.isJust mEnvPath
      libFile dir = dir </> modName <.> "l4"
      exeDir = takeDirectory exePath
      extensionRoot = exeDir </> ".." </> ".."

      envCands     = [ FileCandidate "$JL4_LIBRARY_PATH" (libFile p) | Just p <- [mEnvPath] ]
      rootCand     = FileCandidate "project root" (libFile rootDirectory)
      siblingCands = [ FileCandidate "importer-relative" (libFile (takeDirectory (fromNormalizedFilePath nfp)))
                     | Just nfp <- [mImportingFile] ]
      xdgCand      = FileCandidate "XDG data dir" (xdgDataDir </> "libraries" </> modName <.> "l4")
      bundledCand  = FileCandidate "VSCode bundle" (extensionRoot </> "libraries" </> modName <.> "l4")

      cands = envCands <> [rootCand] <> siblingCands
           <> [ EmbeddedCandidate | not hasExplicit ]
           <> [xdgCand, bundledCand]

      probe (i, c) = case c of
        FileCandidate _ p -> do
          ok <- doesFileExist p
          pure $ if ok then Just (i, c) else Nothing
        EmbeddedCandidate ->
          pure $ if Maybe.isJust (EmbeddedLibraries.lookupEmbeddedLibrary (Text.pack modName))
                   then Just (i, c) else Nothing

  present <- catMaybes <$> traverse probe (zip [1 :: Int ..] cands)

  pure LibraryResolution
    { winner = Maybe.listToMaybe present
    , existing = present
    , candidates = cands
    , searchedPaths = [ p | FileCandidate _ p <- cands ]
    , hasExplicitPath = hasExplicit
    }

-- | Fetch a candidate's content for the shadow check ('warnOnLibraryShadow').
-- File reads are byte-level so the comparison is not locale-sensitive.
candidateContent :: String -> LibraryCandidate -> IO (Maybe BS.ByteString)
candidateContent modName = \case
  FileCandidate _ p -> either (\(_ :: SomeException) -> Nothing) Just <$> tryAny (BS.readFile p)
  EmbeddedCandidate -> pure $ TextEncoding.encodeUtf8 <$> EmbeddedLibraries.lookupEmbeddedLibrary (Text.pack modName)

-- | Canonicalized display of a candidate: when the probed path is a symlink
-- (or otherwise not canonical), append its real target, so a log reader can
-- see /which checkout/ a machine-global entry actually points at.
candidateDisplayCanonical :: LibraryCandidate -> IO Text
candidateDisplayCanonical c = case c of
  EmbeddedCandidate -> pure (candidateDisplay c)
  FileCandidate _ p -> do
    real <- either (\(_ :: SomeException) -> p) id <$> tryAny (canonicalizePath p)
    pure $ candidateDisplay c <> if real == p then "" else " -> " <> Text.pack real

-- | The existing candidates with each FILE kept once, at the rank of its first
-- appearance.
--
-- Two tiers can name one file: the CLI sets the project root to the importing
-- file's own directory, so the root tier and the importer-relative tier probe
-- the same path, and an XDG symlink can point at a copy another tier also
-- reaches. Left in, the shadow warning listed that file twice, once as
-- [chosen] and once as [shadowed], which reads as a copy shadowing itself.
-- Files are compared by canonical path, so a symlink and its target are one
-- file; the embedded stdlib is not a file and is never merged with anything.
distinctCopies :: [(Int, LibraryCandidate)] -> IO [(Int, LibraryCandidate)]
distinctCopies existing = do
  keyed <- traverse (\ic -> (,ic) <$> fileKey (snd ic)) existing
  pure (map snd (List.nubBy sameFile keyed))
  where
    fileKey = \case
      EmbeddedCandidate -> pure Nothing
      FileCandidate _ p ->
        Just . either (\ (_ :: SomeException) -> normalise p) id <$> tryAny (canonicalizePath p)
    sameFile (Just a, _) (Just b, _) = a == b
    sameFile _ _ = False

-- | What one import resolved to, plus everything that was tried (for the
-- not-found diagnostic).
data ImportOutcome = ImportOutcome
  { importUri  :: !(Maybe NormalizedUri)
  , vfsTried   :: ![NormalizedUri]
  , pathsTried :: ![FilePath]
  , embedTried :: !EmbedStatus
    -- ^ What happened at the embedded tier. Kept SEPARATE from 'pathsTried'
    -- because the embed has no path, and the not-found diagnostic listed only
    -- paths — so the one tier that can silently be empty was the one tier the
    -- error could not mention. See 'renderEmbedStatus'.
  }

-- | The embedded-stdlib tier, as the not-found diagnostic needs to describe it.
data EmbedStatus
  = EmbedSkipped
    -- ^ @JL4_LIBRARY_PATH@ is set, so the embed was deliberately not consulted.
  | EmbedEmpty
    -- ^ Consulted, and this binary carries NO embedded libraries at all.
    --
    -- __Unreachable in a binary built from this tree__, because the @fail@ in
    -- "L4.API.EmbeddedLibraries" now stops such a binary from being produced.
    -- Kept anyway: it costs three lines, it explains the failure for the many
    -- already-installed binaries that predate that @fail@, and if the guard is
    -- ever weakened this is the message that says what went wrong.
  | EmbedMissing !Int
    -- ^ Consulted, carries @n@ modules, and this one is not among them.
  deriving stock (Eq, Show)

-- | One entry for the not-found diagnostic's list of tried locations.
renderEmbedStatus :: EmbedStatus -> Text
renderEmbedStatus = \ case
  EmbedSkipped   -> "the stdlib embedded in this binary (skipped: JL4_LIBRARY_PATH is set)"
  EmbedMissing n -> "the stdlib embedded in this binary (" <> Text.pack (show n) <> " modules, not among them)"
  EmbedEmpty     -> Text.unlines
    [ "the stdlib embedded in this binary -- WHICH IS EMPTY."
    , "  That is a BUILD DEFECT, not a problem with your file: this binary carries no"
    , "  standard libraries at all, so no IMPORT of one can ever succeed. If it came"
    , "  from `cabal install`, check that jl4-core.cabal's `data-files` field still"
    , "  precedes every section (`cabal check` reports it if not) and rebuild."
    ]

-- | The first ring of imports reachable from a module, as the files around it
-- with the first repeated at the end (@[a, b, a]@), following 'GetImportEdges'.
firstImportCycleFrom :: NormalizedUri -> Action (Maybe [NormalizedUri])
firstImportCycleFrom start = snd <$> go Set.empty [] start
  where
    go done path u
      | u `elem` path = pure (done, Just (dropWhile (/= u) (reverse path) <> [u]))
      | u `Set.member` done = pure (done, Nothing)
      | otherwise = do
          targets <- maybe [] (map snd) <$> use GetImportEdges u
          let step (d, found@(Just _)) _ = pure (d, found)
              step (d, Nothing) t = go d (u : path) t
          (done', found) <- foldM step (done, Nothing) targets
          pure (Set.insert u done', found)

-- | The file and every module it imports, transitively, root first. Each module
-- appears once. The walk follows 'GetImportEdges', which needs only a first
-- parse of each module, so it reaches modules whose typecheck failed or that sit
-- in a cycle. A module that does not parse is included but not walked further.
importClosure :: NormalizedUri -> Action [NormalizedUri]
importClosure root = reverse . snd <$> go (Set.empty, []) root
  where
    go acc@(seen, out) uri
      | uri `Set.member` seen = pure acc
      | otherwise = do
          edges <- Maybe.fromMaybe [] <$> use GetImportEdges uri
          foldM go (Set.insert uri seen, uri : out) (map snd edges)

-- | Those of a file's imports that a rule may follow: the ones that do not lead
-- back to the file.
--
-- Every rule that recurses over imports must go through this, because a ring
-- of imports must never become a ring of Shake keys. hls-graph stops a key that
-- waits on itself in one chain of calls, but not two threads that enter a ring
-- at different files: each waits for the key the other is running, for ever,
-- and nothing is reported, not even for an edit, which only starts it again.
-- The language server does that as soon as two files of a ring are open, and
-- a service that checks a whole bundle at once does too.
-- 'GetImportEdges' does not recurse, so walking it is safe.
importsThatDoNotLeadBack :: NormalizedUri -> [NormalizedUri] -> Action [NormalizedUri]
importsThatDoNotLeadBack uri imported =
  firstImportCycleFrom uri >>= \ case
    Nothing -> pure imported
    Just _ -> filterM (fmap (uri `notElem`) . importClosure) imported

-- | Whether following IMPORT from a module leads back to it: it is on a ring of
-- imports, or it imports itself. Such a module has no typecheck.
onImportRing :: NormalizedUri -> Action Bool
onImportRing uri = do
  imported <- maybe [] (map snd) <$> use GetImportEdges uri
  (/= imported) <$> importsThatDoNotLeadBack uri imported

-- | Resolve one bare-module-name import. This is the /single/ resolution code
-- path shared by 'GetMixfixRegistry' (parser-hint resolution) and 'GetImports'
-- (typecheck-dependency resolution), so the two rules can never load different
-- sources for the same import (specs/as-built/import-resolution.md §3.3): a module
-- must not parse against source A while typechecking against source B.
--
-- VFS candidates (web/editor in-memory overlays) are checked first, then the
-- filesystem + embedded tiers via 'resolveLibrary'. An embedded winner is
-- /not/ registered anywhere: it is handed back as its 'Shake.embeddedLibraryUri',
-- which 'Shake.getVirtualFile' serves from a pure map.
--
-- An import that resolves to nothing is announced at Warning, once per
-- importing module and module name until it resolves. Both rules above ask
-- about every IMPORT, so announcing on each ask printed one mistake twice, and
-- both copies reached @--json@ diagnostics. The key is cleared when the import
-- resolves, so breaking it again later warns again.
resolveImportShared
  :: Recorder (WithPriority Log)
  -> IORef (Set.Set (String, [Text]))
     -- ^ shadow configurations already warned about this session (warn-once)
  -> IORef (Set.Set (Text, String))
     -- ^ (importing module, module name) pairs already announced as not found
  -> LibraryScope
  -> FilePath          -- ^ root directory
  -> NormalizedUri     -- ^ importing module
  -> String            -- ^ bare module name
  -> Action ImportOutcome
resolveImportShared recorder shadowWarnedRef notFoundWarnedRef scope rootDirectory importerUri modName = do
  outcome <- resolveImportQuietly recorder shadowWarnedRef scope rootDirectory importerUri modName
  let key = ((fromNormalizedUri importerUri).getUri, modName)
  case outcome.importUri of
    Just _ ->
      UnliftIO.atomicModifyIORef' notFoundWarnedRef \s -> (Set.delete key s, ())
    Nothing -> do
      fresh <- UnliftIO.atomicModifyIORef' notFoundWarnedRef \s ->
        if Set.member key s then (s, False) else (Set.insert key s, True)
      when fresh $ logWith recorder Warning $ LogImportResolution $
        case outcome.embedTried of
          EmbedSkipped -> "Module not found (JL4_LIBRARY_PATH is set, embedded libs skipped): " <> Text.pack modName
          _            -> "Module not found: " <> Text.pack modName
  pure outcome

-- | 'resolveImportShared' without the not-found announcement.
resolveImportQuietly
  :: Recorder (WithPriority Log)
  -> IORef (Set.Set (String, [Text]))
  -> LibraryScope
  -> FilePath
  -> NormalizedUri
  -> String
  -> Action ImportOutcome
resolveImportQuietly recorder shadowWarnedRef scope rootDirectory importerUri modName = do
  logWith recorder Info $ LogImportResolution $
    "Resolving import: " <> Text.pack modName <> " from " <> (fromNormalizedUri importerUri).getUri

  -- VFS tier: project:/ scheme (Monaco), importer-relative, root-relative.
  --
  -- These candidates are /speculative/: they are probed before anything is
  -- known to exist there. So the URIs they can name are exactly the URIs a
  -- module can be hijacked at, and nothing that must rank below the filesystem
  -- tier may be reachable from here. That is why the embedded stdlib lives
  -- outside the @file:@ scheme ('Shake.embeddedLibraryUri') rather than at
  -- @./<name>.l4@, which both @rootDirectory == "."@ and a bare embedded
  -- importer URI used to forge.
  let projectUri = toNormalizedUri $ Uri $ Text.pack $ "project:/" <> modName <.> "l4"
      -- 'Nothing' for a non-file importer — notably an embedded library, which
      -- has no directory and so contributes no sibling candidate. Its imports
      -- are then ranked by 'resolveLibrary' alone (project root above embedded,
      -- per Option B′), the same ranking every other importer gets: one module
      -- name stays bound to one source across the whole build.
      relativeUri = do
        nfp <- uriToNormalizedFilePath importerUri
        let dir = takeDirectory $ fromNormalizedFilePath nfp
        pure $ toNormalizedUri $ filePathToUri $ dir </> modName <.> "l4"
      rootUri = toNormalizedUri $ filePathToUri $ rootDirectory </> modName <.> "l4"
      vfsUris = [projectUri] <> Maybe.maybeToList relativeUri <> [rootUri]

  logWith recorder Debug $ LogImportResolution $
    "Checking VFS URIs: " <> Text.intercalate ", " (map ((.getUri) . fromNormalizedUri) vfsUris)

  let checkVfsUri candidateUri = do
        mContent <- use GetFileContents candidateUri
        case mContent of
          Just (_, Just _rope) -> do
            logWith recorder Info $ LogImportResolution $
              "VFS HIT: " <> (fromNormalizedUri candidateUri).getUri
            pure $ Just candidateUri
          _ -> do
            logWith recorder Debug $ LogImportResolution $
              "VFS MISS: " <> (fromNormalizedUri candidateUri).getUri
            pure Nothing

  vfsResult <- runMaybeT $ asum $ map (MaybeT . checkVfsUri) vfsUris

  case vfsResult of
    Just vfsUri -> do
      logWith recorder Info $ LogImportResolution $
        "Found in VFS: " <> (fromNormalizedUri vfsUri).getUri
      -- Resolved above the library tiers entirely, so the embed was never reached.
      pure ImportOutcome { importUri = Just vfsUri, vfsTried = vfsUris, pathsTried = []
                         , embedTried = EmbedSkipped }
    Nothing -> do
      let mImportingNfp = uriToNormalizedFilePath importerUri
      res <- liftIO $ resolveLibrary scope rootDirectory mImportingNfp modName

      -- Detailed candidate accounting + the shadow warning run only when
      -- JL4_LIBRARY_PATH is unset: with the env var set the operator has
      -- already taken explicit control (and the golden suites pin it — their
      -- captured logs must stay machine-independent, while the ambient XDG /
      -- bundle state that this reporting exists to expose is exactly the
      -- machine-dependent part).
      unless res.hasExplicitPath $ do
        statuses <- traverse
          (\(i, c) -> do
            shown <- liftIO $ candidateDisplayCanonical c
            let hit = i `elem` map fst res.existing
            pure $ "[" <> Text.pack (show i) <> "] " <> shown <> (if hit then " (hit)" else " (miss)"))
          (zip [1 :: Int ..] res.candidates)
        logWith recorder Debug $ LogImportResolution $
          "Candidate order for " <> Text.pack modName <> ": " <> Text.intercalate "; " statuses
        warnOnLibraryShadow res

      let embedStatus
            | res.hasExplicitPath = EmbedSkipped
            | n == 0              = EmbedEmpty
            | otherwise           = EmbedMissing n
            where n = Map.size EmbeddedLibraries.embeddedLibraries
          outcome mUri = ImportOutcome
            { importUri = mUri, vfsTried = vfsUris, pathsTried = res.searchedPaths
            , embedTried = embedStatus }

      case res.winner of
        Just (ix, FileCandidate _ fp) -> do
          msg <-
            if res.hasExplicitPath
              then -- Historical wording, captured verbatim by the golden suite
                   -- (which always pins JL4_LIBRARY_PATH); keep it stable.
                   pure $ "Found on filesystem: " <> Text.pack fp
              else do
                real <- liftIO $ either (\(_ :: SomeException) -> fp) id <$> tryAny (canonicalizePath fp)
                pure $ "Found on filesystem (candidate " <> Text.pack (show ix) <> " of "
                     <> Text.pack (show (length res.candidates)) <> "): " <> Text.pack fp
                     <> (if real == fp then "" else " -> " <> Text.pack real)
          logWith recorder Info $ LogImportResolution msg
          pure $ outcome $ Just $ toNormalizedUri $ filePathToUri fp
        Just (ix, EmbeddedCandidate) -> do
          logWith recorder Info $ LogImportResolution $
            "Found in embedded libraries (candidate " <> Text.pack (show ix) <> " of "
            <> Text.pack (show (length res.candidates)) <> "): " <> Text.pack modName
          case EmbeddedLibraries.lookupEmbeddedLibrary (Text.pack modName) of
            Just _ ->
              -- No VFS write: the embedded copy is already readable at its
              -- canonical URI via 'Shake.embeddedLibraryVfs'. Registering it
              -- here would only re-introduce the mid-rule VFS mutation whose
              -- ordering-dependence caused smucclaw/l4-ide#906 in the first place.
              pure $ outcome $ Just $ Shake.embeddedLibraryUri (Text.pack modName)
            Nothing ->
              -- Cannot happen: 'resolveLibrary' only lists 'EmbeddedCandidate'
              -- as existing when the lookup succeeds. Fail soft regardless.
              pure $ outcome Nothing
        -- Not announced here: 'resolveImportShared' does that, once.
        Nothing -> pure $ outcome Nothing
  where
    -- Option E (specs/as-built/import-resolution.md): when several copies of the
    -- same module are visible AND their contents differ, name them all (with
    -- symlinks dereferenced) and say which one wins. Identical copies (e.g. an
    -- XDG symlink pointing at the very sources the embed was built from) stay
    -- silent. Warned once per distinct configuration per session.
    warnOnLibraryShadow res = do
      -- Each file once: see 'distinctCopies'. Counting copies, and listing
      -- them, both go by the deduplicated list.
      copies <- liftIO $ distinctCopies res.existing
      when (length copies >= 2) $ do
        contents <- liftIO $ traverse (\(_, c) -> candidateContent modName c) copies
        let distinct = List.nub (catMaybes contents)
        when (length distinct >= 2) $ do
          shownAll <- liftIO $ traverse (candidateDisplayCanonical . snd) copies
          let key = (modName, shownAll)
          fresh <- UnliftIO.atomicModifyIORef' shadowWarnedRef $ \s ->
            if Set.member key s then (s, False) else (Set.insert key s, True)
          when fresh $ do
            let mark i = if Just i == fmap fst res.winner then "[chosen]   " else "[shadowed] "
                rows = zipWith (\(i, _) shown -> "  " <> mark i <> shown) copies shownAll
            logWith recorder Warning $ LogImportResolution $ Text.unlines $
              [ "Multiple differing copies of module `" <> Text.pack modName <> "` are visible:" ]
              <> rows
              <> [ "The [chosen] copy is used wherever this module is imported. To use a"
                 , "different copy, set JL4_LIBRARY_PATH or place " <> Text.pack modName
                   <> ".l4 in the project root or beside the importing file."
                 ]

-- | The modules a file imports that resolved to nothing, by bare name, in the
-- order they are written, each once.
--
-- 'GetImports' reports an unresolvable IMPORT as a diagnostic and gives it the
-- importing file's own URI as its module, a placeholder that stands for nothing
-- (see @mkImportUri@ there), whereas an IMPORT that resolved names another
-- file, or this one if the file imports itself. So the unresolved ones are the
-- results whose module is the importer, less the self-imports, which have an
-- edge in 'GetImportEdges' and are reported there.
-- The names are the ones 'GetImports' computed, so the two cannot disagree
-- about which module an IMPORT names. A file that does not parse has no
-- imports and yields @[]@: its own error is the one to read.
--
-- For a host that must say so when an uploaded bundle imports something it
-- does not carry (jl4-service), where the diagnostic itself is not in reach.
unresolvedImports :: NormalizedUri -> Action [Text]
unresolvedImports uri = do
  mResolved <- use GetImports uri
  edges <- Maybe.fromMaybe [] <$> use GetImportEdges uri
  let selfImports = [range | (range, target) <- edges, target == uri]
  pure $ case mResolved of
    Just resolved ->
      List.nub
        [ moduleBaseName r.importName
        | r <- resolved
        , r.moduleUri == uri
        , r.importRange `notElem` selfImports
        ]
    Nothing -> []
  where
    moduleBaseName :: Name -> Text
    moduleBaseName n = Text.pack $ takeBaseName $ Text.unpack $ rawNameToText $ rawName n

-- | The imports of a file that name a module, in the order they are written:
-- 'GetImports' without the ones that resolved to nothing (see 'unresolvedImports').
-- 'GetLazyEvaluationDependenciesFile' evaluates these. 'GetTypeCheckDependencies'
-- leaves the same imports unchecked, but keeps them in its list with no
-- typecheck, so that 'importsOk' counts them.
--
-- Those carry the importing file's own URI as a placeholder, so reading one as
-- a dependency makes a file depend on itself. 'CheckModule' and
-- 'GetLazyEvaluationDependenciesFile' are keyed by file alone, so that would be
-- a cycle in the engine's own keys, and it would stop the run with a
-- 'StackException' instead of reporting the module that is missing, which
-- 'GetImports' has already done. Before smucclaw\/l4-ide#1008 the keys carried a
-- call stack, and the same placeholder was a self-dependency that only added a
-- misleading "Your module depends on itself" to the diagnostics.
--
-- This does not hide an import cycle. A file that really imports itself also
-- resolves to its own URI and is dropped here too; 'GetImportEdges' reports it
-- on the IMPORT. And a module on a ring has no typecheck ('onImportRing'), so
-- evaluating one stops there, before it follows any import.
dependencyImports :: NormalizedUri -> Action [ImportResult]
dependencyImports uri = filter (\r -> r.moduleUri /= uri) <$> use_ GetImports uri

-- | The rules of a session that may use every tier of the library ladder: the
-- CLI, the REPL and the language server. See 'LibraryScope'.
jl4Rules :: EvaluateLazy.EvalConfig -> FilePath -> Recorder (WithPriority Log) -> Rules ()
jl4Rules = jl4RulesIn AmbientLibraries

jl4RulesIn :: LibraryScope -> EvaluateLazy.EvalConfig -> FilePath -> Recorder (WithPriority Log) -> Rules ()
jl4RulesIn scope evalConfig rootDirectory recorder = do
  -- Session-scoped memory for 'resolveImportShared''s shadow warning, so a
  -- given shadow configuration is reported once, not on every re-resolution.
  shadowWarnedRef <- UnliftIO.newIORef Set.empty
  -- ...and for its not-found warning, which two rules would otherwise each print.
  notFoundWarnedRef <- UnliftIO.newIORef Set.empty
  let resolveImport :: NormalizedUri -> String -> Action ImportOutcome
      resolveImport = resolveImportShared recorder shadowWarnedRef notFoundWarnedRef scope rootDirectory

  define shakeRecorder $ \GetLexTokens uri -> do
    mRope <- runMaybeT $
      MaybeT (snd <$> use_ GetFileContents uri)
      <|> do
        -- TODO: how do we actually invalidate this VFS file
        -- (except by opening in the same editor session)
        -- do we check the last modified time or smth like that?
        -- I think basically as it is now we don't do anything like
        -- that and the current time check is basically redundant
        file <- hoistMaybe $ uriToNormalizedFilePath uri
        lift $ addVirtualFileFromFS file

    case mRope of
      Nothing -> pure ([mkSimpleFileDiagnostic uri (mkSimpleDiagnostic "file/unreadable" (fromNormalizedUri uri).getUri "could not obtain file contents" Nothing)], Nothing)
      Just rope -> do
        let contents = Rope.toText rope
        case Lexer.execLexer uri contents of
          Left errs -> do
            let diags = toList $ fmap mkParseErrorDiagnostic errs
            pure (fmap (mkSimpleFileDiagnostic uri) diags, Nothing)
          Right ts ->
            -- The redundant-@lang hint: a module that declares nothing is
            -- English, so `@lang en` can go. A hint, the lowest severity the
            -- LSP has: it exists so that a stale skill or generator cannot
            -- quietly put the line back, and it changes nothing about exit
            -- codes or evaluation.
            let langHints = map (mkSimpleFileDiagnostic uri . mkRedundantLangEnHint) (Parser.redundantLangEnRanges ts)
            in pure (langHints, Just (ts, contents))

  -- | GetMixfixRegistry collects mixfix hints from the current module AND all imports.
  -- This enables cross-module mixfix resolution.
  define shakeRecorder $ \GetMixfixRegistry uri -> do
    (tokens, contents) <- use_ GetLexTokens uri
    case Parser.execProgramParserForTokens uri contents tokens of
      Left _errs ->
        -- If we can't parse at all, return empty registry
        pure ([], Just Parser.emptyMixfixHintRegistry)
      Right (firstProg, _) -> do
        -- Get local mixfix hints from this module
        let localHints = Parser.buildMixfixHintRegistry firstProg

        -- Extract imports from first-pass parse (import syntax doesn't need mixfix)
        let extractImport :: TopDecl Name -> [Name]
            extractImport = \case
              Import _ (MkImport _ n _) -> [n]
              _ -> []
            importNames = foldTopDecls extractImport firstProg

        -- Resolve import URIs via the exact code path GetImports uses
        -- ('resolveImportShared'), so parser-hint resolution can never pick a
        -- different source than typecheck resolution (specs/as-built/import-resolution.md §3.3).
        let resolveImportUri :: Name -> Action (Maybe NormalizedUri)
            resolveImportUri n = do
              let modName = takeBaseName $ Text.unpack $ rawNameToText $ rawName n
              outcome <- resolveImport uri modName
              pure outcome.importUri

        -- Resolve all import URIs
        resolvedUris <- catMaybes <$> traverse resolveImportUri importNames

        -- Recursively get mixfix hints from imported modules
        importedHints <- mconcat . catMaybes <$> (uses GetMixfixRegistry =<< importsThatDoNotLeadBack uri resolvedUris)

        -- Combine local + imported hints
        let combinedHints = localHints <> importedHints
        pure ([], Just combinedHints)

  define shakeRecorder $ \GetImportEdges uri -> do
    (tokens, contents) <- use_ GetLexTokens uri
    case Parser.execProgramParserForTokens uri contents tokens of
      Left _errs -> pure ([], Just [])
      Right (firstProg, _) -> do
        let extractImport :: TopDecl Name -> [(Maybe SrcRange, Name)]
            extractImport = \case
              Import _ (MkImport a n _) -> [(rangeOf a, n)]
              _ -> []
            resolveEdge (range, n) = do
              let modName = takeBaseName $ Text.unpack $ rawNameToText $ rawName n
              outcome <- resolveImport uri modName
              pure (fmap (\u -> (range, u)) outcome.importUri)
        edges <- catMaybes <$> traverse resolveEdge (foldTopDecls extractImport firstProg)
        let selfImportDiags =
              [ mkSimpleFileDiagnostic uri
                  (mkSimpleDiagnostic "import/self-import" "import" "This IMPORT names the file it is in. A file cannot import itself." (fromSrcRange <$> range))
              | (range, target) <- edges
              , target == uri
              ]
        pure (selfImportDiags, Just edges)

  define shakeRecorder $ \GetParsedAst uri -> do
    (tokens, contents) <- use_ GetLexTokens uri
    -- Get combined mixfix hints (local + all imports)
    combinedHints <- use_ GetMixfixRegistry uri
    -- Parse with full mixfix knowledge
    case Parser.execProgramParserForTokensWithHints combinedHints uri contents tokens of
      Left errs -> do
        let diags = toList $ fmap mkParseErrorDiagnostic errs
        pure (fmap (mkSimpleFileDiagnostic uri) diags , Nothing)
      Right (finalProg, warns) -> do
        let nlgDiags = fmap mkNlgWarning warns
            lintDiags = fmap mkAndOrLintWarning $ Lint.checkAndOrDepth finalProg
            allDiags = nlgDiags <> lintDiags
        pure (fmap (mkSimpleFileDiagnostic uri) allDiags, Just finalProg)

  define shakeRecorder $ \GetImports uri -> do
    let -- NOTE: we curently don't allow any relative or absolute file paths, just bare module names
        mkImportPath :: Import Name -> Action (Maybe SrcRange, String, ImportOutcome)
        mkImportPath (MkImport a n _mr) = do
          let modName = takeBaseName $ Text.unpack $ rawNameToText $ rawName n
          outcome <- resolveImport uri modName
          pure (rangeOf a, modName, outcome)

        mkImportUri (range, modName, outcome) = case outcome.importUri of
          Just u ->
            pure ([], range, u)
          Nothing ->
            -- nub: the CLI sets the project root to the importing file's own
            -- directory, so the root and importer-relative tiers coincide and
            -- the list used to repeat every path twice.
            let allPaths = List.nub
                  ( map ((.getUri) . fromNormalizedUri) outcome.vfsTried
                 <> map Text.pack outcome.pathsTried )
                 <> [renderEmbedStatus outcome.embedTried]
                diag = mkSimpleFileDiagnostic uri
                  $ mkSimpleDiagnostic
                    "import/module-not-found"
                    (fromNormalizedUri uri).getUri
                    (Text.unlines
                      [ "I could not find a module with this name: " <> Text.pack modName
                      , "I have tried the following locations:"
                      , Text.intercalate ",\n" allPaths
                      ])
                    (fromSrcRange <$> range)
             in pure ([diag], range, uri)

        mkDiagsAndImports :: TopDecl Name -> Ap Action [([FileDiagnostic], ImportResult)]
        mkDiagsAndImports = \ case
          Import _a i@(MkImport _ n _) -> Ap do
            (diag, r, u) <- mkImportUri =<< mkImportPath i
            pure [(diag, MkImportResult n r u)]
          _ -> pure []


    prog <- use_ GetParsedAst uri
    (diags, imports) <- fmap unzip $ getAp $ foldTopDecls mkDiagsAndImports prog
    pure (concat diags, Just imports)

  define shakeRecorder $ \GetTypeCheckDependencies uri -> do
    imports <- use_  GetImports uri
    -- An import that resolves to this file is either one that finds no module
    -- ('GetImports' resolves those here, and reports them) or the file
    -- importing itself ('GetImportEdges' reports that). It is not typechecked:
    -- 'CheckModule' is keyed by file alone, so that would be the rule waiting
    -- on itself (see 'dependencyImports', which drops the same imports from the
    -- evaluation). Nor is an import that leads back to this file
    -- ('importsThatDoNotLeadBack'); 'CheckModule' reports that. Each is kept in
    -- the list, with no typecheck, so that 'importsOk' counts it.
    checkable <- importsThatDoNotLeadBack uri (filter (/= uri) (map (.moduleUri) imports))
    results <- uses CheckModule checkable
    let byUri = Map.fromList (zip checkable results)
        ress = [ (i, join (Map.lookup i.moduleUri byUri)) | i <- imports ]
    pure ([], Just ress)

  -- The call stack is ignored, and nothing is reported here: the diagnostics
  -- belong to 'CheckModule', so a module's errors are stored once, not once
  -- per key that reads it.
  define shakeRecorder $ \(AttachCallStack _cs TypeCheckNoCallstack) uri ->
    ([],) <$> use CheckModule uri

  define shakeRecorder $ \CheckModule uri -> do
    -- This publishes the error for a file that imports itself.
    _            <- use GetImportEdges uri
    parsed       <- use_ GetParsedAst uri
    importResults <- use_ GetTypeCheckDependencies uri
    onRing       <- onImportRing uri
    -- An import with no typecheck is usually in a ring of imports. Find it, so
    -- the message can name the files instead of the engine's rule names.
    rings <- traverse
      (\(imp, mTc) -> case mTc of
          Nothing | imp.moduleUri /= uri -> firstImportCycleFrom imp.moduleUri
          _ -> pure Nothing)
      importResults
    let (imported, dependencies) = unzip [ (i, tc) | (i, Just tc) <- importResults ]
        fileName u = Text.takeWhileEnd (/= '/') (getUri (fromNormalizedUri u))
        arrows = Text.intercalate " -> " . map fileName
        -- What is wrong with an imported module, if anything, as its diagnostic
        -- code and message. The error itself is reported in that module; this
        -- points at it from the IMPORT.
        importProblem :: ImportResult -> Maybe [NormalizedUri] -> Maybe TypeCheckResult -> Maybe (Text, Text)
        importProblem imp ring = \case
          Nothing -> Just $ case ring of
            Just r
              | uri `elem` r ->
                  ( "import/cycle"
                  , "This IMPORT makes a ring of imports: " <> arrows (startingAt uri r)
                    <> ". Files cannot import each other in a ring."
                  )
              | otherwise ->
                  ( "import/cycle"
                  , "The imported module " <> modName <> " is in a ring of imports: " <> arrows r
                    <> ". Files cannot import each other in a ring."
                  )
            Nothing -> ("import/module-has-errors", "The imported module " <> modName <> " could not be checked; see the errors in it.")
          Just tc
            | e : _ <- tc.errors ->
                Just
                  ( "import/module-has-errors"
                  , "The imported module " <> modName <> " has errors"
                      <> maybe "" (\r -> " (line " <> Text.pack (show r.start.line) <> ": " <> firstLine e <> ")") (rangeOf e)
                  )
            | not tc.success -> Just ("import/module-has-errors", "The imported module " <> modName <> " has errors.")
            | not tc.importsOk -> Just ("import/module-has-errors", "The imported module " <> modName <> " imports a module with errors.")
            | otherwise -> Nothing
          where
            modName = rawNameToText (rawName imp.importName)
            -- The same ring, read from @u@: [b, a, b] from a is [a, b, a].
            startingAt u r = case break (== u) (List.init r) of
              (before, after) -> after <> before <> take 1 after
            firstLine e = Text.strip $ Maybe.fromMaybe "" $ Maybe.listToMaybe $ concatMap Text.lines $ TypeCheck.prettyCheckError e.kind
        importDiags =
          [ mkSimpleFileDiagnostic uri (mkSimpleDiagnostic code "import" msg (fromSrcRange <$> imp.importRange))
          | ((imp, mTc), ring) <- zip importResults rings
          -- An IMPORT that finds no module resolves to its own file, and
          -- 'GetImports' already reports it on that IMPORT.
          , imp.moduleUri /= uri
          , Just (code, msg) <- [importProblem imp ring mTc]
          ]

    let parsedAndAnnotated = overImports (updateImport $ map (\res -> (res.importName, res.moduleUri)) imported) parsed

    let unionCheckStates :: TypeCheck.CheckState -> TypeCheckResult -> TypeCheck.CheckState
        unionCheckStates cState tcRes =
          TypeCheck.MkCheckState
          { substitution = tcRes.substitution
          , supply = cState.supply
          , infoMap = IV.empty
          , nlgMap = IV.empty
          , scopeMap = IV.empty
          , descMap = IV.empty
          , plural = False
          , bindLog = []
          , bindLogLen = 0
          }
        -- NOTE: tcRes.entityInfo is already zonked (the final substitution is
        -- applied when the TypeCheckResult is built below), as
        -- 'unionImportedCheckEnv' requires.
        unionCheckEnv cEnv tcRes =
          TypeCheck.unionImportedCheckEnv cEnv tcRes.environment tcRes.entityInfo tcRes.mixfixRegistry
        -- NOTE: we don't want to leak the inference variables from the substitution
        initCheckState = set #substitution Map.empty $ foldl' unionCheckStates TypeCheck.initialCheckState dependencies
        initCheckEnv = foldl' unionCheckEnv (TypeCheck.initialCheckEnv uri) dependencies
        result = TypeCheck.doCheckProgramWithDependencies initCheckState initCheckEnv parsedAndAnnotated
        -- NOTE: only 'SError' diagnostics count against 'success'; 'SInfo' and
        -- 'SWarn' (e.g. exhaustiveness/redundancy warnings) are non-fatal.
        -- All diagnostics are still published to the editor below regardless
        -- of this partition — it decides which go to 'infos' and which to 'errors'.
        (infos, errors) = partition ((/= TypeCheck.SError) . TypeCheck.severity) result.errors
    pure $ if onRing then (importDiags, Nothing) else
      ( importDiags <> fmap (checkErrorToDiagnostic >>= mkFileDiagnosticWithSource uri) result.errors
      , Just TypeCheckResult
        { module' = result.program
        , substitution = result.substitution
        , environment = result.environment
        , entityInfo = applyFinalSubstitution result.substitution uri result.entityInfo
        -- NOTE: warnings (e.g. CONSIDER exhaustiveness) must not fail the
        -- typecheck: downstream rules like EvaluateLazy depend on
        -- SuccessfulTypeCheck, and a file with only warnings should still
        -- evaluate its directives.
        , success = all ((/= TypeCheck.SError) . TypeCheck.severity) errors
        , infos
        , errors  -- Include actual errors (OutOfScopeError etc.) for implicit ASSUME extraction
        , infoMap = result.infoMap
        , nlgMap = result.nlgMap
        , scopeMap = result.scopeMap
        , descMap = result.descMap
        , dependencies = closeDependencies dependencies
        , importsOk = all (\(_, mTc) -> maybe False (\tc -> tc.success && tc.importsOk) mTc) importResults
          -- An IMPORT that finds no module resolves to the file that has it
          -- ('GetImports'), and is reported there; it does not stop that file
          -- being evaluated, so it does not stop a file that imports that one
          -- either. So each import is asked for its own 'importsEvaluable',
          -- and not for its 'importsOk'.
        , importsEvaluable = all (\(imp, mTc) -> imp.moduleUri == uri || maybe False (\tc -> tc.success && tc.importsEvaluable) mTc) importResults
        , mixfixRegistry = result.mixfixRegistry
        }
      )

  define shakeRecorder \ListRootDirectory _emptyUri -> do
    cts <- liftIO $ listL4Files rootDirectory
    pure ([], Just cts)

  define shakeRecorder \ListOwnDirectory uri -> do
    case fromNormalizedFilePath <$> uriToNormalizedFilePath uri of
      Nothing -> pure ([], Just [])
      Just fp -> liftIO do
        uris <- listL4Files $ takeDirectory fp
        pure ([], Just uris)

  -- NOTE: currently it's not possible to get references coming from the original reference
  defineWithCallStack shakeRecorder $ \GetReverseDependenciesNoCallStack cs uri -> do
    potentialDependencies <-
      (<>)
        <$> useNoFile_ ListRootDirectory
        <*> use_ ListOwnDirectory uri
    importers <-
      mapMaybe
        (\(importerUri, imports) -> if uri `elem` map (.moduleUri) imports then Just importerUri else Nothing)
       . zip potentialDependencies
       <$> uses_ GetImports potentialDependencies
    transitiveImporters <- concat <$> uses_ (AttachCallStack (uri : cs) GetReverseDependenciesNoCallStack) importers
    pure ([], Just $ importers <> transitiveImporters)

  define shakeRecorder $ \SuccessfulTypeCheck f -> do
    typeCheckResult <- use_ TypeCheck f
    if typeCheckResult.success
      then pure ([], Just typeCheckResult)
      else pure ([], Nothing)

  define shakeRecorder $ \ExportCheck f -> do
    mTc <- use SuccessfulTypeCheck f
    case mTc of
      Nothing -> pure ([], Just [])
      Just tcRes -> do
        let declares = foldMap (Shape.moduleDeclares . (.module')) (tcRes : transitiveDependencies tcRes)
            errs = Export.checkExports (Shape.shapeEnvFromDeclares declares tcRes.entityInfo) tcRes.module'
        pure (map (mkSimpleFileDiagnostic f . exportErrorToDiagnostic) errs, Just errs)

  -- Callers build this key with a call stack ('EvaluateLazy' below, @l4 lts@,
  -- the service, the LSP's visualiser); it is ignored, and the work is done
  -- once per file by 'GetLazyEvaluationDependenciesFile'.
  define shakeRecorder $ \(AttachCallStack _cs GetLazyEvaluationDependencies) f ->
    ([],) <$> use GetLazyEvaluationDependenciesFile f

  -- Evaluates a module on top of its imports' heaps, keyed by file alone, for
  -- the reason given at 'CheckModule'. Until smucclaw\/l4-ide#1008 the
  -- imports recursed with a growing call stack in the key, so an imported
  -- module, and every #EVAL and #ASSERT in it, was evaluated once per import
  -- path, each time into a heap of its own. Everything above a module now
  -- shares its one heap, as everything above a module in a chain always did; a
  -- thunk forced from one importer is forced for all of them. Two importers
  -- forcing one thunk at once is the case the NOTE above 'evalRef' allows for:
  -- a thunk is blackholed per thread, so the second thread evaluates it too.
  define shakeRecorder $ \GetLazyEvaluationDependenciesFile f -> do
    imports <- dependencyImports f
    tcRes   <- use_  SuccessfulTypeCheck f
    deps    <- fmap catMaybes $ uses GetLazyEvaluationDependenciesFile $ map (.moduleUri) imports
    let environment = mconcat (fst <$> deps)
    -- A caller that shows the directives of one module only has the others
    -- evaluated with no trace ('EvaluateLazy.traceOnlyIn'): collecting a trace
    -- nobody reads costs time and memory in proportion to the work the
    -- directive does.
    let moduleConfig = case evalConfig.traceOnlyIn of
          Just entry | entry /= f -> evalConfig { EvaluateLazy.tracePolicy = cliDefaultPolicy }
          _                       -> evalConfig
    (ownEnv, ownDirectives) <- liftIO (EvaluateLazy.execEvalModuleWithEnv moduleConfig tcRes.entityInfo environment tcRes.module')
    pure ([], Just (ownEnv <> environment, ownDirectives))

  -- A module whose imports did not all typecheck is not evaluated, as a module
  -- with errors of its own is not ('evaluable').
  define shakeRecorder $ \EvaluateLazy uri -> do
    tc <- use_ SuccessfulTypeCheck uri
    if not (evaluable tc)
      then pure ([], Nothing)
      else do
        res  <- use_ (AttachCallStack [uri] GetLazyEvaluationDependencies) uri
        let results = snd res
            -- A caller that prints each trace itself asks for diagnostics without
            -- them ('EvaluateLazy.traceInDiagnostic'); the results keep theirs.
            forDiagnostic r
              | evalConfig.traceInDiagnostic = r
              | otherwise                    = r { EvaluateLazy.trace = Nothing }
        pure (mkSimpleFileDiagnostic uri . evalLazyResultToDiagnostic . forDiagnostic <$> results, Just results)

  define shakeRecorder $ \LexerSemanticTokens f -> do
    (tokens, _) <- use_ GetLexTokens f
    case runSemanticTokensM (defaultSemanticTokenCtx ()) tokens of
      Left err -> do
        logWith recorder Error $ LogTraverseAnnoError "Lexer" err
        pure ([], Nothing)
      Right tokenized -> do
        pure ([], Just tokenized)

  define shakeRecorder $ \ParserSemanticTokens f -> do
    prog <- use_ GetParsedAst f
    case runSemanticTokensM (defaultSemanticTokenCtx CValue) prog of
      Left err -> do
        logWith recorder Error $ LogTraverseAnnoError "Parser" err
        pure ([], Nothing)
      Right tokenized -> do
        pure ([], Just tokenized)

  define shakeRecorder $ \TypeCheckedSemanticTokens f -> do
    tcRes <- use_ SuccessfulTypeCheck f
    case runSemanticTokensM (defaultSemanticTokenCtx ()) tcRes.module' of
      Left err -> do
        logWith recorder Error $ LogTraverseAnnoError "TypeCheck" err
        pure ([], Nothing)
      Right tokenized -> do
        pure ([], Just tokenized)

  define shakeRecorder $ \GetSemanticTokens f -> do
    toks <-
      semanticTokensUsing
        -- Order matters, 'SemanticTokens' earlier in the list are preferred over later ones.
        [ useWithOptionalStale TypeCheckedSemanticTokens
        , useWithOptionalStale ParserSemanticTokens
        , useWithOptionalStale LexerSemanticTokens
        ]
        f
    pure ([], Just toks)

  define shakeRecorder $ \GetRelSemanticTokens f -> do
    tokens <- use_ GetSemanticTokens f
    -- Sort tokens by position before relativizing. The type-checked semantic tokens
    -- may be returned in a different order than their source positions, which breaks
    -- relativizeTokens (it computes relative positions assuming sorted input).
    let sortedTokens = List.sortOn (.start) tokens
    let semanticTokens = relativizeTokens $ fmap toSemanticTokenAbsolute sortedTokens
    case encodeTokens defaultSemanticTokensLegend semanticTokens of
      Left err -> do
        logWith recorder Error $ LogRelSemanticTokenError err
        pure ([], Nothing)
      Right relSemTokens ->
          pure ([], Just relSemTokens)
  define shakeRecorder $ \ResolveReferenceAnnotations uri -> do
      (tokens, _) <- use_ GetLexTokens uri

      -- Collect @ref-map annotations from tokens
      -- Note: @ref-src (CSV file loading) has been removed for WASM compatibility
      let references = foldMap withRefMap tokens

          mps = if null references
            then Nothing
            else Just $ mkReferences tokens references

      pure ([], mps)

  define shakeRecorder $ \GetReferences uri -> do
    tcRes <- use_ TypeCheck uri

    let spanOf resolved
          = maybe
              mempty
              (singletonReferenceMapping $ getUnique resolved)
              -- NOTE: the source range of the actual Name
              (rangeOf resolved)

        refMapping :: ReferenceMapping
          = foldMap spanOf
          $ toResolved tcRes.module'
            <> foldMap (toResolved . (.module')) tcRes.dependencies

    pure ([], Just refMapping)

  define shakeRecorder $ \ExactPrint f -> do
    parsed <- use_ GetParsedAst f
    let pfp = (fromNormalizedUri f).getUri
    pure case ExactPrint.exactprint parsed of
      Left trErr -> ([mkSimpleFileDiagnostic f $ mkSimpleDiagnostic "internal/exactprint-failed" pfp (prettyTraverseAnnoError trErr) Nothing], Nothing)
      Right ep'd -> ([], Just ep'd)

  where
    shakeRecorder = cmapWithPrio ShakeLog recorder
    mkSimpleFileDiagnostic nfp diag =
      FileDiagnostic
        { fdFilePath = nfp
        , fdShouldShowDiagnostic = ShowDiag
        , fdLspDiagnostic = diag
        , fdOriginalSource = NoMessage
        }

    mkFileDiagnosticWithSource nfp diag orig =
      FileDiagnostic
        { fdFilePath = nfp
        , fdShouldShowDiagnostic = ShowDiag
        , fdLspDiagnostic = diag
        , fdOriginalSource = MkSomeMessage orig
        }

    mkNlgWarning :: Resolve.Warning -> Diagnostic
    mkNlgWarning warn =
        Diagnostic
          { _range = rangeOfResolveWarning warn
          , _severity = Just LSP.DiagnosticSeverity_Warning
          , _code = diagnosticCode code
          , _codeDescription = diagnosticCodeDescription code
          , _source = Just "parser"
          , _message = prettyNlgResolveWarning warn
          , _tags = Nothing
          , _relatedInformation = Nothing
          , _data_ = Nothing
          }
      where
        code = annotationWarningCode warn

    mkAndOrLintWarning :: Lint.AndOrWarning -> Diagnostic
    mkAndOrLintWarning warn =
        Diagnostic
          { _range = srcRangeToLspRange warn.warningRange
          , _severity = Just LSP.DiagnosticSeverity_Warning
          , _code = diagnosticCode "lint/and-or-same-indentation"
          , _codeDescription = diagnosticCodeDescription "lint/and-or-same-indentation"
          , _source = Just "linter"
          , _message = Text.pack $ "AND and OR operators appear at the same indentation level (column " <> show warn.conflictingColumn <> "). This may indicate a precedence error - please use indentation to clarify precedence; in a pinch, parentheses may also be used."
          , _tags = Nothing
          , _relatedInformation = Nothing
          , _data_ = Nothing
          }

    mkParseErrorDiagnostic :: PError -> Diagnostic
    mkParseErrorDiagnostic parseError = mkSimpleDiagnostic parseError.code parseError.origin parseError.message (Just parseError.range)

    mkSimpleDiagnostic :: Text -> Text -> Text -> Maybe SrcSpan -> Diagnostic
    mkSimpleDiagnostic code origin _message range =
      Diagnostic
        { _range = srcSpanToLspRange range
        , _severity = Just LSP.DiagnosticSeverity_Error
        , _code = diagnosticCode code
        , _codeDescription = diagnosticCodeDescription code
        , _source = Just origin
        , _message
        , _tags = Nothing
        , _relatedInformation = Nothing
        , _data_ = Nothing
        }

    -- | The redundant @\@lang en@ hint: severity Hint, the lowest the LSP
    -- has, sourced "linter" like the lints above. The range is the whole
    -- @\@lang@ line, which is the thing to delete.
    mkRedundantLangEnHint :: SrcRange -> Diagnostic
    mkRedundantLangEnHint range =
      Diagnostic
        { _range = srcRangeToLspRange (Just range)
        , _severity = Just LSP.DiagnosticSeverity_Hint
        , _code = diagnosticCode "lint/redundant-lang-en"
        , _codeDescription = diagnosticCodeDescription "lint/redundant-lang-en"
        , _source = Just "linter"
        , _message = "A module that declares nothing is English; this line can go."
        , _tags = Nothing
        , _relatedInformation = Nothing
        , _data_ = Nothing
        }

    evalLazyResultToDiagnostic :: EvaluateLazy.EvalDirectiveResult -> Diagnostic
    evalLazyResultToDiagnostic r@(EvaluateLazy.MkEvalDirectiveResult range res _mtrace) = do
      Diagnostic
        { _range = srcRangeToLspRange range
        , _severity = Just (diagnosticSeverityToLsp (Diagnostic.evalResultSeverity res))
        , _code = diagnosticCode code
        , _codeDescription = diagnosticCodeDescription code
        , _source = Just "eval"
        , _message = EvaluateLazy.prettyEvalDirectiveResult r
        , _tags = Nothing
        , _relatedInformation = Nothing
        , _data_ = Nothing
        }
      where
        code = EvaluateLazy.evalDirectiveCode res

    exportErrorToDiagnostic :: Export.ExportError -> Diagnostic
    exportErrorToDiagnostic err =
      Diagnostic
        { _range = srcRangeToLspRange (Export.exportErrorRange err)
        , _severity = Just (translateSeverity (Export.exportErrorSeverity err))
        , _code = diagnosticCode code
        , _codeDescription = diagnosticCodeDescription code
        , _source = Just "export"
        , _message = Text.unlines (Export.prettyExportError err)
        , _tags = Nothing
        , _relatedInformation = Nothing
        , _data_ = Nothing
        }
      where
        code = Export.exportErrorCode err

    checkErrorToDiagnostic :: CheckErrorWithContext -> Diagnostic
    checkErrorToDiagnostic checkError =
      Diagnostic
        { _range = srcRangeToLspRange (rangeOf checkError)
        , _severity = Just (translateSeverity (TypeCheck.severity checkError))
        , _code = diagnosticCode code
        , _codeDescription = diagnosticCodeDescription code
        , _source = Just "check"
        , _message = Text.unlines (TypeCheck.prettyCheckError checkError.kind)
        , _tags = Nothing
        , _relatedInformation = Nothing
        , _data_ = Nothing
        }
      where
        code = TypeCheck.checkErrorCode checkError.kind

-- | The language server's severity for one of L4's own.
diagnosticSeverityToLsp :: Diagnostic.DiagnosticSeverity -> DiagnosticSeverity
diagnosticSeverityToLsp = \case
  Diagnostic.DSError       -> LSP.DiagnosticSeverity_Error
  Diagnostic.DSWarning     -> LSP.DiagnosticSeverity_Warning
  Diagnostic.DSInformation -> LSP.DiagnosticSeverity_Information
  Diagnostic.DSHint        -> LSP.DiagnosticSeverity_Hint

translateSeverity :: TypeCheck.Severity -> DiagnosticSeverity
translateSeverity TypeCheck.SInfo  = LSP.DiagnosticSeverity_Information
translateSeverity TypeCheck.SWarn  = LSP.DiagnosticSeverity_Warning
translateSeverity TypeCheck.SError = LSP.DiagnosticSeverity_Error

srcRangeToLspRange :: Maybe SrcRange -> LSP.Range
srcRangeToLspRange Nothing = LSP.Range (LSP.Position 0 0) (LSP.Position 0 0)
srcRangeToLspRange (Just range) = LSP.Range (srcPosToLspPosition range.start) (srcPosToLspPosition range.end)

pointRange :: Position -> Range
pointRange pos = Range pos pos

srcSpanToLspRange :: Maybe SrcSpan -> LSP.Range
srcSpanToLspRange Nothing = LSP.Range (LSP.Position 0 0) (LSP.Position 0 0)
srcSpanToLspRange (Just range) = LSP.Range (srcPosToLspPosition range.start) (srcPosToLspPosition range.end)

srcPosToLspPosition :: SrcPos -> LSP.Position
srcPosToLspPosition s =
  LSP.Position
    { _character = fromIntegral $ s.column - 1
    , _line = fromIntegral $ s.line - 1
    }

lspPositionToSrcPos :: LSP.Position -> SrcPos
lspPositionToSrcPos (LSP.Position { _character = c, _line = l }) =
  MkSrcPos (fromIntegral $ l + 1) (fromIntegral $ c + 1)

-- | The text of an annotation warning, shared with the web editor's check
-- ('L4.API.l4Check').
prettyNlgResolveWarning :: Resolve.Warning -> Text
prettyNlgResolveWarning = annotationWarningMessage

listL4Files :: FilePath -> IO [NormalizedUri]
listL4Files dir = do
  files <- filterM doesFileExist . map (dir </>) =<< listDirectory dir
  pure $ toNormalizedUri . filePathToUri <$> filter ((== ".l4") . takeExtension) files


rangeOfResolveWarning :: Resolve.Warning -> LSP.Range
rangeOfResolveWarning = srcSpanToLspRange . annotationWarningSpan

-- ----------------------------------------------------------------------------
-- Helpers for implementing syntax highlighting
-- ----------------------------------------------------------------------------

-- | Similar to 'useWithStale', but instead of returning a 'zeroMapping' for 'PositionMapping'
-- when the rule is up-to-date, we return 'Nothing', to indicate that this rule is not stale.
--
-- We use this to implement short-circuting in semantic token generation.
useWithOptionalStale :: IdeRule k v => k -> NormalizedUri ->  Action (Maybe (v, Maybe PositionMapping))
useWithOptionalStale f nuri = do
  r <- use f nuri
  case r of
    Nothing -> do
      toks <- useWithStale f nuri
      pure $ fmap (fmap Just) toks
    Just toks ->
      pure $ Just (toks, Nothing)

applyPositionMapping :: [SemanticToken] -> PositionMapping -> [SemanticToken]
applyPositionMapping semTokens positionMapping =
  Maybe.mapMaybe
    ( \t ->
        case toCurrentPosition positionMapping t.start of
          Nothing -> Nothing
          Just newPos -> Just (t & #start .~ newPos)
    )
    semTokens

-- | @'semanticTokensUsing' phases@
--
-- Helper function for defining multi-phase semantic syntax highlighting.
--
-- Each phase can produce '[SemanticToken]'s and 'PositionMapping' if the result is outdated.
-- Tokens obtained from earlier phases take precedence over tokens from later phases.
--
-- If one of the phases is up-to-date, i.e. 'Maybe PositionMapping' is 'Nothing',
-- then we don't run later phases.
semanticTokensUsing ::
  [NormalizedUri -> Action (Maybe ([SemanticToken], Maybe PositionMapping))] ->
  (NormalizedUri -> Action [SemanticToken])
semanticTokensUsing phases uri = do
  (_, tokens) <- foldM go (False, []) phases
  pure tokens
 where
  -- Just like a fold, but with short circuiting behaviour.
  go (True, earlierTokens) _phase = pure (True, earlierTokens)
  go (False, earlierTokens) phase = do
    tokens <- phase uri
    case tokens of
      Nothing -> do
        pure (False, earlierTokens)
      Just (toks, mpm) -> case mpm of
        Nothing -> pure (True, mergeSameLengthTokens earlierTokens toks)
        Just pm -> pure (False, mergeSameLengthTokens earlierTokens (applyPositionMapping toks pm))

  -- We assume that semantic tokens do *not* change its length, no matter whether they
  -- have been lexed, parsed or typechecked.
  -- A rather bold assumption, tbh. It will almost definitely not hold
  -- up in practice, but let's do one step at a time.
  mergeSameLengthTokens :: [SemanticToken] -> [SemanticToken] -> [SemanticToken]
  mergeSameLengthTokens [] bs = bs
  mergeSameLengthTokens as [] = as
  mergeSameLengthTokens (a : as) (b : bs) = case compare a.start b.start of
    -- a.start == b.start
    -- Same token, only print one
    EQ -> a : mergeSameLengthTokens as bs
    -- a.start < b.start
    LT -> a : mergeSameLengthTokens as (b : bs)
    -- a.start > b.start
    GT -> b : mergeSameLengthTokens (a : as) bs
