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
import L4.Nlg (promoteHeadInputNlg)
import Optics (gplate, toListOf, (%), (^.))
import qualified L4.Lexer as Lexer
import qualified L4.SmartPunctuation as SP
import qualified L4.IgnoredAnnotation as IA
import qualified L4.Parser as Parser
import L4.Parser.AnnotationWarning (annotationWarningCode, annotationWarningMessage, annotationWarningSpan)
import qualified L4.Parser.ResolveAnnotation as Resolve
import L4.Parser.SrcSpan
import L4.DirectiveFilter (filterEveryDirective)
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
import LSP.L4.FolderListing (cachedListingWith, newListingCache, readFolder)
import Data.Time.Clock.POSIX (getPOSIXTime)
import System.Environment (getExecutablePath, lookupEnv)
import qualified L4.API.EmbeddedLibraries as EmbeddedLibraries
import qualified L4.Ontology as Ontology
import qualified L4.Import.ModuleNameCase as ModuleNameCase
import qualified L4.Utils.IntervalMap as IV

type instance RuleResult GetLexTokens = ([PosToken], Text)
data GetLexTokens = GetLexTokens
  deriving stock (Generic, Show, Eq)
  deriving anyclass (NFData, Hashable)

-- | The typed source ('messageOfL') attached to a no-break-space (U+00A0)
-- lint diagnostic, carrying just enough for a code action to build its fix:
-- the single character's own range (never the whole whitespace token's), so
-- the fix touches exactly the offending character. Produced by 'jl4Rules'\'s
-- @GetLexTokens@ rule (the AndOr lint at 'mkAndOrLintWarning' is the sibling
-- plumbing this follows) from 'L4.SmartPunctuation.nbspHitsInToken'.
data NbspLint = MkNbspLint
  { range :: SrcRange
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (NFData)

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

-- | The modules a file imports, each with the range of its @IMPORT@. Unlike
-- 'GetImports', this has an answer for a file in an import cycle. An @IMPORT@
-- that resolves to no module is left out.
type instance RuleResult GetImportEdges = [(Maybe SrcRange, NormalizedUri)]
data GetImportEdges = GetImportEdges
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
  -- An @IMPORT@ that finds no module counts against it, in this module or in
  -- one it imports, so that the @IMPORT@ of a module with one says that it
  -- imports a module with errors. 'success' doesn't depend on it: a module
  -- checks against what its imports did provide.
  , importsEvaluable :: Bool
  -- ^ Whether the imports leave this module evaluable ('evaluable'): every
  -- module it imports, transitively, was found, typechecks, and is not in a
  -- ring of imports. An @IMPORT@ that finds no module does not count, in this
  -- module or in one it imports: 'GetImports' leaves it out of its result, and
  -- it has an error of its own (@import/module-not-found@). Computed as
  -- 'importsOk' is, from the imports 'GetImports' returns, so a module that
  -- imports itself counts in neither; the REPL and 'evaluable' ask it by this
  -- name.
  , mixfixRegistry :: TypeCheck.MixfixRegistry
  , sectionPaths :: TypeCheck.SectionPaths
    -- ^ Where each binding this module can see was defined, section-wise,
    -- including those reached through its imports. Propagated to importers by
    -- 'unionCheckStates' so an imported name can be named under its defining
    -- section. See 'L4.TypeCheck.Types.SectionPaths'.
  , operatorInputs :: TypeCheck.OperatorInputs
  , implicitReaders :: Set Unique
    -- ^ Definitions with a non-empty read-set, this module's and its
    -- dependencies'. Propagated to importers by 'unionCheckEnv' so that an
    -- @\@export@ reaching one can be refused. See
    -- 'L4.TypeCheck.Types.CheckResult.implicitReaders'.
  , untypedAssumeReaders :: TypeCheck.UntypedAssumeReaders
    -- ^ The names that read an @ASSUME@ with no type, this module's and its
    -- dependencies'. Propagated to importers by 'unionCheckEnv', for the same
    -- refusal of an @\@export@. See
    -- 'L4.TypeCheck.Types.CheckResult.untypedAssumeReaders'.
  , inputDefaults :: TypeCheck.InputDefaults
    -- ^ The @TYPICALLY@ defaults of this module's rules and records, and its
    -- dependencies'. Propagated to importers by 'unionCheckEnv' so that a named
    -- application of an imported rule, or a construction of an imported record,
    -- can leave a defaulted input or field out. See
    -- 'L4.TypeCheck.Types.CheckResult.inputDefaults'.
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
--
-- __'nlgMap' is not forced at all.__ It is a strict fold over the checker's map
-- ('outputNlgMap'), so forcing it even to its first constructor builds all of
-- it, by walking the module three times. Only hover reads it, and a third of
-- the time of @l4 check@ went on building it (measured 2026-12-11).
instance NFData TypeCheckResult where
  rnf TypeCheckResult {..} =
    rnf module'
    `seq` rnf substitution
    `seq` infoMap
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
    `seq` rnf sectionPaths
    `seq` rnf operatorInputs
    `seq` rnf implicitReaders
    `seq` rnf untypedAssumeReaders
    `seq` rnf inputDefaults

-- | The module a result belongs to.
moduleUriOf :: TypeCheckResult -> NormalizedUri
moduleUriOf tc = case tc.module' of MkModule _ u _ -> u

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

-- | The modules of the Ontology view: the file, then every module it reaches
-- through IMPORT, once each, a library marked as one
-- ('Ontology.isLibraryModule').
ontologyModules :: TypeCheckResult -> [Ontology.OntologyModule]
ontologyModules root =
  Ontology.MkOntologyModule Ontology.RootModule root.module'
    : [ Ontology.MkOntologyModule (roleOf d) d.module' | d <- transitiveDependencies root ]
 where
  roleOf d
    | Ontology.isLibraryModule (moduleUriOf root) (moduleUriOf d) = Ontology.LibraryModule
    | otherwise = Ontology.ImportModule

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
    -- Ruled 2026-10-12 (bench "Main Wave Rulings", card R5, option A), with
    -- conditions; see specs\/todo\/LIBRARY-RESOLUTION-SHADOW-SPEC.md §10: a
    -- deployment resolves its own files and the built-in stdlib, nothing from the
    -- host; an IMPORT that resolves to nothing is logged at WARN when a bundle is
    -- compiled or rebuilt after a restart, and refused only if a later ruling
    -- says so.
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
    -- embedded once its name is listed there; measured 2026-12-04, see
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
  , searchedPaths   :: ![FilePath]          -- ^ filesystem paths probed
  , tiersInOrder    :: ![LibraryCandidate]
    -- ^ every tier in ladder order, for the not-found diagnostic, INCLUDING the
    -- embedded one when @JL4_LIBRARY_PATH@ suppressed it. Distinct from
    -- 'candidates', which lists only what was actually probed and whose 1-based
    -- indices the winner line and the shadow warning cite: adding an unprobed
    -- entry there would renumber both. The diagnostic needs the ladder rather
    -- than the probe list, because it claims to print the locations in the order
    -- they were tried, and the embedded tier's rank is 4 of 6 -- it used to be
    -- appended last whatever its rank.
  , hasExplicitPath :: !Bool
    -- ^ True if JL4_LIBRARY_PATH is set (embedded copy not consulted). Always
    -- False under 'EmbeddedStdlibOnly', which does not read the variable.
  , caseVariantsFound :: ![(Int, LibraryCandidate, [FilePath])]
    -- ^ The file tiers whose folder holds the module's file only under other
    -- capitals (smucclaw/l4-ide#1080): the tier's 1-based index into
    -- 'candidates', the tier, and the names of those entries. Such a file is
    -- never a copy of the module, so it is in neither 'winner' nor 'existing'.
    --
    -- Collected for every file tier ranked ABOVE the winner, and for every
    -- file tier when nothing won, by listing the folder WHATEVER the existence
    -- probe said: a case-sensitive disk says no for @dayDate.l4@ beside
    -- @daydate.l4@, and the not-found hint and the skipped-variant warning
    -- must not depend on the disk. A variant below the winner could not have
    -- won under any rule, so it is not collected, and neither is the
    -- importing file itself: see 'importerCaseVariant'.
  , importerCaseVariant :: !(Maybe FilePath)
    -- ^ The importing file's own name as its folder lists it (@Foo.l4@), when
    -- a tier that 'caseVariantsFound' looks at lists it as the asked module
    -- under other capitals (@IMPORT foo@). Kept out of 'caseVariantsFound',
    -- because offering a file its own name tells it to import itself, and kept
    -- here so the messages can say what is true instead: the name is the
    -- file's own, and a module cannot import itself.
  , embeddedCaseVariants :: ![Text]
    -- ^ Embedded stdlib modules whose names differ from the asked one only in
    -- capitals. Empty when the embedded tier was not probed (JL4_LIBRARY_PATH
    -- is set), because suggesting a module the run cannot see would mislead.
  , unlistedFolders :: ![FilePath]
    -- ^ Folders where the existence probe found the module's file but whose
    -- entries could not be listed, so the capitals could not be checked. The
    -- existence answer stands there, as it did before the case rule: refusing
    -- would break a setup that works for a check that could not be made.
  }

-- | How 'resolveLibraryWith' looks at the disk.
--
-- Separate from the resolver so a test can stand in for a case-insensitive
-- disk (the macOS and Windows defaults) on a case-sensitive one: PR CI runs
-- @jl4-lsp-test@ on Linux only, where a real disk already refuses
-- @dayDate.l4@ beside @daydate.l4@, so a test that used the real disk there
-- would pass with or without the case rule.
data LibraryProbe = LibraryProbe
  { probeExists  :: FilePath -> IO Bool
    -- ^ does a file exist at this path (the operating system's answer, which
    -- ignores capitals on a case-insensitive disk)
  , probeListing :: FilePath -> IO (Maybe ModuleNameCase.Listing)
    -- ^ the entries of a folder, indexed for the case rule ('readListing'),
    -- 'Nothing' when it cannot be listed. The session keeps the index with the
    -- listing ('cachedListingWith'), so a folder is folded once per read.
  }

-- | The real disk.
realLibraryProbe :: LibraryProbe
realLibraryProbe = LibraryProbe
  { probeExists  = doesFileExist
  , probeListing = readListing
  }

-- | 'readFolder', indexed for 'ModuleNameCase.classifyIn'. The index is built
-- when first asked: once per kept listing, at every read of a folder not kept.
readListing :: FilePath -> IO (Maybe ModuleNameCase.Listing)
readListing dir = fmap ModuleNameCase.indexListing <$> readFolder dir

-- | What the existence probe and the folder's listing said about one file tier.
data FileTierAnswer
  = TierPresent
    -- ^ the file exists, spelled as asked (or the listing could not tell)
  | TierAbsent
    -- ^ no file, under any capitals the operating system would accept
  | TierCaseOnly [FilePath]
    -- ^ the operating system said yes, but the folder holds the file only
    -- under these other capitals: refused
  | TierUnlisted
    -- ^ the operating system said yes and the folder could not be listed:
    -- kept, see 'unlistedFolders'
  deriving stock (Eq, Show)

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
--
-- __Capitals count__ (smucclaw/l4-ide#1080). A file tier holds the module only
-- when its folder has an entry spelled exactly @<modName>.l4@. The embedded
-- tier and every in-memory map already compared names exactly; the file tiers
-- asked 'doesFileExist', which a case-insensitive disk answers yes for any
-- capitalisation, and the hit was then loaded under the asked spelling. So on a
-- Mac @IMPORT dayDate@ found @daydate.l4@ through @JL4_LIBRARY_PATH@ or the XDG
-- store (there with no shadow warning, because the embedded tier, compared
-- exactly, missed), loaded a second copy beside an @IMPORT daydate@, and fooled
-- the exporters' "is this the stdlib" checks; on Linux, in the web playground
-- and in jl4-service the same line failed. The rule is stated once, in
-- "L4.Import.ModuleNameCase": a file the disk reports is refused only on a
-- positive sighting of a case variant ('ModuleNameCase.CaseVariantEntries'),
-- never on a name the listing merely spells in another Unicode normal form.
resolveLibrary :: LibraryScope -> FilePath -> Maybe NormalizedFilePath -> String -> IO LibraryResolution
resolveLibrary = resolveLibraryWith realLibraryProbe

-- | 'resolveLibrary' against a chosen 'LibraryProbe'.
resolveLibraryWith :: LibraryProbe -> LibraryScope -> FilePath -> Maybe NormalizedFilePath -> String -> IO LibraryResolution
resolveLibraryWith probe scope rootDirectory mImportingFile =
  resolveLibraryFor probe scope rootDirectory mImportingFile mImportingFile

-- | 'resolveLibraryWith', told which file counts as the importing one when that
-- is not the file that wrote the IMPORT ('ImporterStandIns'). It decides only
-- which file is set apart in 'importerCaseVariant'; the folders searched are
-- still those of the file that wrote the IMPORT.
resolveLibraryFor :: LibraryProbe -> LibraryScope -> FilePath -> Maybe NormalizedFilePath -> Maybe NormalizedFilePath -> String -> IO LibraryResolution
resolveLibraryFor _probe EmbeddedStdlibOnly _rootDirectory _mImportingFile _mSelf modName =
  pure LibraryResolution
    { winner = Maybe.listToMaybe present
    , existing = present
    , candidates = [EmbeddedCandidate]
    , searchedPaths = []
    , tiersInOrder = [EmbeddedCandidate]
    , hasExplicitPath = False
    , caseVariantsFound = []
    , importerCaseVariant = Nothing
    , embeddedCaseVariants = ModuleNameCase.caseVariants (Text.pack modName) EmbeddedLibraries.embeddedLibraryNames
    , unlistedFolders = []
    }
  where
    present = [ (1, EmbeddedCandidate)
              | Maybe.isJust (EmbeddedLibraries.lookupEmbeddedLibrary (Text.pack modName)) ]
resolveLibraryFor probe AmbientLibraries rootDirectory mImportingFile mSelf modName = do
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

      -- ONE definition of the ladder. 'cands' is what gets probed; 'tiers' is
      -- what the not-found diagnostic lists. They differ in exactly one entry,
      -- and writing the order out twice is how they would come to differ in
      -- more than one.
      tiers = envCands <> [rootCand] <> siblingCands
           <> [EmbeddedCandidate]
           <> [xdgCand, bundledCand]
      cands = [ c | c <- tiers, not (hasExplicit && c == EmbeddedCandidate) ]
      indexed = zip [1 :: Int ..] cands

  -- Each folder is listed at most once per resolution: from the CLI the
  -- project root and the importer-relative tier are the same folder.
  listingCache <- UnliftIO.newIORef (Map.empty :: Map.Map FilePath (Maybe ModuleNameCase.Listing))
  let listingOf dir = do
        cached <- Map.lookup dir <$> UnliftIO.readIORef listingCache
        case cached of
          Just l -> pure l
          Nothing -> do
            l <- probe.probeListing dir
            UnliftIO.modifyIORef' listingCache (Map.insert dir l)
            pure l
      matchOf p =
        fmap (\ listing -> ModuleNameCase.classifyIn listing (takeFileName p))
          <$> listingOf (takeDirectory p)

      -- Pass 1, the copies: what the operating system reports, minus the
      -- files whose folder spells them only with other capitals.
      answer c = case c of
        FileCandidate _ p -> do
          ok <- probe.probeExists p
          if not ok then pure TierAbsent else do
            m <- matchOf p
            pure $ case m of
              Nothing -> TierUnlisted
              Just (ModuleNameCase.CaseVariantEntries vs) -> TierCaseOnly vs
              -- 'NoEntry' with a yes from the disk is a name listed in another
              -- Unicode normal form (HFS+ decomposes): the file IS there.
              Just _ -> TierPresent
        EmbeddedCandidate ->
          pure $ if Maybe.isJust (EmbeddedLibraries.lookupEmbeddedLibrary (Text.pack modName))
                   then TierPresent else TierAbsent

  answers <- traverse (\ (i, c) -> (i, c,) <$> answer c) indexed
  let present = [ (i, c) | (i, c, a) <- answers, a `elem` [TierPresent, TierUnlisted] ]
      aboveWinner i = maybe True (\ (w, _) -> i < w) (Maybe.listToMaybe present)

  -- The importing file is never a near miss of what it imports: @Foo.l4@
  -- that writes @IMPORT foo@ would otherwise be told to import @Foo@, which is
  -- itself, or to rename itself to @foo.l4@, which makes it import itself, and a
  -- module cannot do that. It is still refused above, as any variant is, and it is
  -- set apart in 'importerCaseVariant' so that the messages can say so.
  -- Compared by canonical path, because the two spellings of one file
  -- differ: from @l4 check Zzself.l4@ the importer is the relative
  -- @Zzself.l4@ and the folder's entry is @./Zzself.l4@, two strings that are
  -- not equal (measured 2026-11-21 on a Mac, on HFS+ and APFS volumes).
  let canonical f = either (\ (_ :: SomeException) -> normalise f) id <$> tryAny (canonicalizePath f)
  importerSelf <- traverse (canonical . fromNormalizedFilePath) mSelf
  let nearMisses i c p vs = do
        marked <- case importerSelf of
          Nothing -> pure [ (False, e) | e <- vs ]
          Just self -> traverse (\ e -> (, e) . (== self) <$> canonical (takeDirectory p </> e)) vs
        let others = [ e | (False, e) <- marked ]
        pure ([ e | (True, e) <- marked ], if null others then Nothing else Just (i, c, others))

  -- Pass 2, the near misses: every file tier above the winner, listed whatever
  -- the existence probe said (see 'caseVariantsFound').
  nearMissesByTier <- forM [ x | x@(i, _, _) <- answers, aboveWinner i ] $ \ case
    (i, c@(FileCandidate _ p), TierCaseOnly vs) -> nearMisses i c p vs
    (i, c@(FileCandidate _ p), TierAbsent) -> do
      m <- matchOf p
      case m of
        Just (ModuleNameCase.CaseVariantEntries vs) -> nearMisses i c p vs
        _ -> pure ([], Nothing)
    _ -> pure ([], Nothing)
  let variants = catMaybes (map snd nearMissesByTier)

  pure LibraryResolution
    { winner = Maybe.listToMaybe present
    , existing = present
    , candidates = cands
    , searchedPaths = [ p | FileCandidate _ p <- cands ]
    , tiersInOrder = tiers
    , hasExplicitPath = hasExplicit
    , caseVariantsFound = variants
    , importerCaseVariant = Maybe.listToMaybe (concatMap fst nearMissesByTier)
    , embeddedCaseVariants =
        if EmbeddedCandidate `elem` cands
          then ModuleNameCase.caseVariants (Text.pack modName) EmbeddedLibraries.embeddedLibraryNames
          else []
    , unlistedFolders = [ takeDirectory p | (_, FileCandidate _ p, TierUnlisted) <- answers ]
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

-- | A @file:@ URI that reads back as the path it was built from.
--
-- Every candidate URI the resolver hands downstream is turned back into a
-- FilePath before anything is read: 'GetLexTokens' falls back to
-- @uriToNormalizedFilePath@ plus 'Shake.addVirtualFileFromFS'. So a URI that
-- does not round-trip names a file that does not exist -- and the resulting
-- failure is SILENT at the IMPORT, because the import counted as resolved and
-- the load failure lands on the bogus URI instead (smucclaw/l4-ide#971).
--
-- The trap is that a RELATIVE path cannot be spelled in a @file:@ URI at all.
-- 'filePathToUri' emits @file://<escaped path>@ with no leading slash, so the
-- escaped path lands in the URI's /authority/; and lsp-types' @uriToFilePath@
-- prepends the authority WITHOUT un-escaping it
-- (@Language.LSP.Protocol.Types.Uri.platformAdjustFromUriPath@, lsp-types
-- 2.3.0.1). Every percent-escape therefore survives literally: a module whose
-- basename is written in Hebrew letters goes out as @file://%D7%A7...@ and
-- comes back as a filename that begins with a literal percent sign, which
-- nothing can open. An ASCII basename escapes to itself, which is why this
-- stayed invisible for as long as every module name in the corpus was ASCII --
-- and it is not only a non-ASCII problem, since a space or a literal @%@ in a
-- basename is lost the same way.
--
-- An ABSOLUTE path has a leading slash, so it lands in the URI's /path/, which
-- @uriToFilePath@ does un-escape. Hence: keep the relative spelling whenever it
-- does round-trip -- so the resolution logs the golden suite captures verbatim
-- do not move -- and fall back to the absolute one only for a path that would
-- otherwise be lost.
roundTrippingFileUri :: FilePath -> IO NormalizedUri
roundTrippingFileUri fp
  | readsBack = pure asGiven
  | otherwise = toNormalizedUri . filePathToUri <$> makeAbsolute fp
  where
    asGiven = toNormalizedUri (filePathToUri fp)
    readsBack =
      (fromNormalizedFilePath <$> uriToNormalizedFilePath asGiven) == Just (normalise fp)

-- | What one import resolved to, plus everything that was tried (for the
-- not-found diagnostic).
data ImportOutcome = ImportOutcome
  { importUri  :: !(Maybe NormalizedUri)
  , vfsTried   :: ![NormalizedUri]
  , libTried   :: ![LibraryCandidate]
    -- ^ The filesystem + embedded ladder, in the order it was probed
    -- ('LibraryResolution'’s @tiersInOrder@), so the not-found diagnostic can
    -- list the locations in that order.
  , embedTried :: !EmbedStatus
    -- ^ What happened at the embedded tier: 'libTried' says WHERE the embed sits
    -- in the ladder, this says what came of consulting it — including that it was
    -- not consulted at all. Separate because the embed has no path, and the
    -- not-found diagnostic listed only paths, so the one tier that can silently
    -- be empty was the one tier the error could not mention. See
    -- 'renderEmbedStatus'.
  , caseVariantNames :: ![Text]
    -- ^ The names, among those the import could have reached, that are close to
    -- the asked one: the base names of the @.l4@ entries in
    -- 'caseVariantsFound', which differ from it only in capitals and which an
    -- IMPORT could load; the file names, ending included, of the other entries
    -- there (@rates.L4@), which no IMPORT can load; then 'embeddedCaseVariants'.
    -- What the not-found diagnostic's hints name
    -- ('ModuleNameCase.caseVariantHint', 'ModuleNameCase.wrongEndingHint'), each
    -- taking the names that concern it; empty when the import resolved, and
    -- when nothing is that close.
  , ownModuleVariant :: !(Maybe Text)
    -- ^ The importing file's own module name (@Foo@) when its folder lists it
    -- as the asked module under other capitals ('importerCaseVariant'), and
    -- the import did not resolve. With no 'caseVariantNames' to offer, the
    -- not-found diagnostic then says that a module cannot import itself
    -- ('ModuleNameCase.selfImportHint').
  , skippedCaseVariantWarning :: !(Maybe Text)
    -- ^ The skipped-variant warning's text ('skippedCaseVariantMessage', or
    -- 'selfCaseVariantMessage' when the file passed over is the importing
    -- file itself) when the import resolved but passed a file over, on EVERY
    -- resolution, where
    -- the log line is once per session: 'GetImports' publishes it as a
    -- Warning on the IMPORT, so an editor lists it with the problems
    -- (smucclaw/l4-ide#1080).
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

-- | One location an unresolved import was tried at, as the not-found
-- diagnostic lists it.
data TriedLocation = TriedLocation
  { display       :: !Text
    -- ^ how this location is printed
  , sameFileAs    :: !(Maybe FilePath)
    -- ^ the absolute, normalised path this entry names, when it names a file at
    -- all. Two entries sharing it are ONE location, however differently they are
    -- spelled. 'Nothing' for the @project:@ VFS key and for the embedded stdlib,
    -- neither of which is a path.
  , spelledAsPath :: !Bool
    -- ^ True when 'display' is a plain filesystem path rather than a URI
  }

-- | The not-found diagnostic's list of locations: one line per location, in tier
-- order, spelled as a plain path wherever any of the entries for that location
-- is one.
--
-- Deduped by 'sameFileAs' — the file — rather than by rendered text, because the
-- VFS tier prints URIs and the filesystem tiers print paths, and when the project
-- root is the importing file's own directory (which is what the CLI sets it to)
-- those are the same file. So a CLI run printed
--
-- >     file://zz-nope.l4,
-- >     zz-nope.l4,
--
-- two lines that read as a repeat, for one place looked in once; in an LSP
-- session it was four lines for two locations. A text-level @nub@ cannot see
-- that, because the two spellings differ.
--
-- The path spelling wins because the URI is a VFS key rather than anything the
-- user wrote: @file://zz-nope.l4@ is a /relative/ @file:@ URI, which is not a
-- location a reader can go and look at, while @zz-nope.l4@ is the name they
-- typed. And the location is printed at the rank of the entry whose spelling
-- won — so a file the VFS tier and a filesystem tier both name appears at the
-- filesystem tier's rank, and the list comes out in the order of the ladder
-- table the reader is about to compare it against
-- (doc\/reference\/libraries\/resolution.md). Positioning it at its FIRST try
-- instead was built and measured: it put the project directory above
-- @$JL4_LIBRARY_PATH@, because the VFS probe of that directory precedes every
-- filesystem tier, which is true and reads as wrong.
dedupeTriedLocations :: [TriedLocation] -> [Text]
dedupeTriedLocations locs =
  [ l.display | (i, l) <- indexed, chosenIndex (keyOf l) == Just i ]
  where
    indexed = zip [0 :: Int ..] locs
    -- A location with no path is keyed on its own text, which is what the
    -- text-level `nub` did for every entry.
    keyOf l = maybe (Left l.display) Right l.sameFileAs
    chosenIndex k =
      let grp = [ il | il@(_, l) <- indexed, keyOf l == k ]
       in fst <$> (Maybe.listToMaybe (filter ((.spelledAsPath) . snd) grp)
                   <|> Maybe.listToMaybe grp)

-- | Every location an unresolved import was tried at, in the order it was tried,
-- ready to print. 'makeAbsolute' is what makes two spellings of one file
-- comparable; it reads the current directory and touches nothing else, and a
-- failure falls back to the entry's own spelling, which still collapses exact
-- duplicates.
triedLocations :: ImportOutcome -> IO [Text]
triedLocations outcome = do
  vfs <- traverse vfsLoc outcome.vfsTried
  lib <- traverse libLoc outcome.libTried
  pure $ dedupeTriedLocations (vfs <> lib)
  where
    absKey p = either (\ (_ :: SomeException) -> normalise p) id <$> tryAny (makeAbsolute p)
    vfsLoc u = do
      key <- traverse (absKey . fromNormalizedFilePath) (uriToNormalizedFilePath u)
      pure TriedLocation
        { display = (fromNormalizedUri u).getUri
        , sameFileAs = key
        , spelledAsPath = False
        }
    libLoc = \ case
      EmbeddedCandidate -> pure TriedLocation
        { display = renderEmbedStatus outcome.embedTried
        , sameFileAs = Nothing
        , spelledAsPath = False
        }
      FileCandidate _ p -> do
        key <- absKey p
        pure TriedLocation
          { display = Text.pack (normalise p)
          , sameFileAs = Just key
          , spelledAsPath = True
          }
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

-- | One step of the walk 'typeCheckWalk' makes.
data TypeCheckStep
  = EnterModule NormalizedUri
    -- ^ the module is reached: it is parsed and its imports are resolved
  | LeaveModule NormalizedUri
    -- ^ the modules it imports are checked, and so now is it
  deriving stock (Eq, Show)

-- | The modules that type checking a file type-checks, depth first, in the order
-- the imports are written: the file, and whatever each of them imports that a
-- rule may follow ('importsThatDoNotLeadBack'). So a module reached only through
-- a ring of imports, or only through a file that does not parse, is not among
-- them, though 'importClosure' has it.
typeCheckWalk :: NormalizedUri -> Action [TypeCheckStep]
typeCheckWalk root = do
  -- looked for once: with no ring anywhere below the file, there is none to
  -- avoid at any module on the way
  ring <- firstImportCycleFrom root
  let follow uri imports
        | Maybe.isNothing ring = pure imports
        | otherwise = importsThatDoNotLeadBack uri imports
      go acc@(seen, steps) uri
        | uri `Set.member` seen = pure acc
        | otherwise = do
            imports <- maybe [] (map (.moduleUri)) <$> use GetImports uri
            followed <- follow uri (filter (/= uri) imports)
            (seen', steps') <- foldM go (Set.insert uri seen, EnterModule uri : steps) followed
            pure (seen', LeaveModule uri : steps')
  reverse . snd <$> go (Set.empty, []) root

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
-- path shared by 'GetImportEdges' (the import graph) and 'GetImports'
-- (typecheck-dependency resolution), so the two rules can never load different
-- sources for the same import (specs/as-built/import-resolution.md §3.3).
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
  :: LibraryProbe
  -> Recorder (WithPriority Log)
  -> IORef (Set.Set (String, [Text]))
     -- ^ shadow configurations already warned about this session (warn-once)
  -> IORef (Set.Set (String, [Text]))
     -- ^ skipped case variants already warned about this session (warn-once)
  -> IORef (Set.Set (Text, String))
     -- ^ (importing module, module name) pairs already announced as not found
  -> LibraryScope
  -> FilePath          -- ^ root directory
  -> NormalizedUri     -- ^ importing module
  -> String            -- ^ bare module name
  -> Action ImportOutcome
resolveImportShared probe recorder shadowWarnedRef caseSkipWarnedRef notFoundWarnedRef scope rootDirectory importerUri modName = do
  outcome <- resolveImportQuietly probe recorder shadowWarnedRef caseSkipWarnedRef scope rootDirectory importerUri modName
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

-- | Files that stand in for another as the importer of what they IMPORT, keyed
-- by the stand-in. jl4-repl checks each expression in an in-memory file beside
-- the loaded one, holding a copy of its text, and registers that file here, so
-- an IMPORT of the loaded file's own name under other capitals is still told
-- that a module cannot import itself (smucclaw/l4-ide#1080). 'jl4RulesIn'
-- registers it empty, and no other host writes to it.
newtype ImporterStandIns = ImporterStandIns (IORef (Map.Map NormalizedFilePath NormalizedFilePath))
instance IsIdeGlobal ImporterStandIns

-- | 'resolveImportShared' without the not-found announcement.
resolveImportQuietly
  :: LibraryProbe
  -> Recorder (WithPriority Log)
  -> IORef (Set.Set (String, [Text]))
  -> IORef (Set.Set (String, [Text]))
  -> LibraryScope
  -> FilePath
  -> NormalizedUri
  -> String
  -> Action ImportOutcome
resolveImportQuietly probe recorder shadowWarnedRef caseSkipWarnedRef scope rootDirectory importerUri modName = do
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
      relativePath = do
        nfp <- uriToNormalizedFilePath importerUri
        let dir = takeDirectory $ fromNormalizedFilePath nfp
        pure $ dir </> modName <.> "l4"
      rootPath = rootDirectory </> modName <.> "l4"
  -- 'roundTrippingFileUri', not a bare 'filePathToUri': a relative candidate
  -- path whose basename needs percent-escaping does not survive the URI round
  -- trip, so the VFS key it produces cannot be read back (#971).
  vfsFileUris <- liftIO $ traverse roundTrippingFileUri $
    Maybe.maybeToList relativePath <> [rootPath]
  let vfsUris = projectUri : vfsFileUris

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
      pure ImportOutcome { importUri = Just vfsUri, vfsTried = vfsUris, libTried = []
                         , embedTried = EmbedSkipped, caseVariantNames = []
                         , ownModuleVariant = Nothing
                         , skippedCaseVariantWarning = Nothing }
    Nothing -> do
      let mImportingNfp = uriToNormalizedFilePath importerUri
      ImporterStandIns standInsRef <- getIdeGlobalAction
      standIns <- UnliftIO.readIORef standInsRef
      let mSelf = (\ nfp -> Map.findWithDefault nfp nfp standIns) <$> mImportingNfp
      res <- liftIO $ resolveLibraryFor probe scope rootDirectory mImportingNfp mSelf modName

      -- Only when a file was found and its folder could not be listed, which
      -- no ordinary run meets, so the logs the golden suite captures are
      -- unchanged.
      forM_ res.unlistedFolders $ \ dir ->
        logWith recorder Debug $ LogImportResolution $
          "Could not list " <> Text.pack dir <> " to check the capitals of "
          <> Text.pack (modName <.> "l4") <> "; using the file the disk reports"

      -- Not gated on JL4_LIBRARY_PATH, unlike the shadow warning below, and
      -- never said about an IMPORT inside the embedded library: see
      -- 'skippedCaseVariants'.
      skipped <- liftIO $ skippedCaseVariants res
      warnOnSkippedCaseVariant skipped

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
            { importUri = mUri, vfsTried = vfsUris, libTried = res.tiersInOrder
            , embedTried = embedStatus
            , caseVariantNames =
                if Maybe.isJust mUri then [] else
                  [ Text.pack (if takeExtension e == ".l4" then dropExtension e else e)
                  | (_, _, es) <- res.caseVariantsFound, e <- es ]
                  <> res.embeddedCaseVariants
            , ownModuleVariant =
                if Maybe.isJust mUri then Nothing else
                  Text.pack . dropExtension <$> res.importerCaseVariant
            , skippedCaseVariantWarning = snd <$> skipped
            }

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
          -- See 'roundTrippingFileUri': a relative @fp@ whose basename needs
          -- percent-escaping would otherwise be handed on as a URI that reads
          -- back as a different, nonexistent file.
          resolvedUri <- liftIO $ roundTrippingFileUri fp
          pure $ outcome $ Just resolvedUri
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

    -- The skipped-variant warning (smucclaw/l4-ide#1080). The import resolved,
    -- but a file ranked above the copy it used has the module's name in other
    -- capitals (@Math.l4@ beside a file that writes @IMPORT math@). Before the
    -- case rule a Mac used that file and the shadow warning said so; under the
    -- rule the file is not a copy, and without this nothing would say it was
    -- passed over. On Linux nothing ever did.
    --
    -- Unlike the shadow warning it is printed whether or not JL4_LIBRARY_PATH
    -- is set: the file passed over is the user's own, not ambient machine
    -- state, and the message names files by their name and the tier in words,
    -- never by path, so it is the same on every machine and cannot make a
    -- golden machine-dependent. Warned once per configuration per session, as
    -- the shadow warning is, because two rules resolve every import.
    --
    -- Not said about an IMPORT written inside the embedded library:
    -- @currency@'s @IMPORT jurisdiction@ would otherwise tell a user with a
    -- @Jurisdiction.l4@ in the project root to change an IMPORT they cannot see
    -- and did not write. The library is still kept from loading that file; it
    -- is only not reported. A library loaded from a folder tier (the XDG store,
    -- the editor bundle) has a @file:@ URI and is not recognised as one.
    --
    -- When the only file passed over is the importing file itself (@Math.l4@
    -- that writes @IMPORT math@), the warning says that, and that a module
    -- cannot import itself, rather than offer the file its own name. A file
    -- whose name differs from the IMPORT only in its extension's capitals
    -- (@math.L4@) is not a near match of its own module name, so for it
    -- nothing is said, as for any file passed over that the IMPORT could
    -- never have named.
    skippedCaseVariants res
      | embeddedImporter = pure Nothing
      | otherwise = case res.winner of
          Nothing -> pure Nothing
          Just (_, chosen) -> do
            let found = [ (lbl, takeDirectory p </> e) | (_, FileCandidate lbl p, es) <- res.caseVariantsFound, e <- es ]
                asked = Text.pack modName
                ownName = Text.pack . dropExtension . takeFileName
            if null found then pure $ case res.importerCaseVariant of
                Just own | not (null (ModuleNameCase.caseVariants asked [ownName own])) ->
                  Just ( ["the importing file " <> Text.pack own, candidateDisplay chosen]
                       , selfCaseVariantMessage asked chosen own )
                _ -> Nothing
            else do
              -- One entry per file: from the CLI the project root and the
              -- importer-relative tier are one folder.
              keyed <- traverse
                (\ (lbl, f) -> (,(lbl, f)) . either (\ (_ :: SomeException) -> normalise f) id <$> tryAny (canonicalizePath f))
                found
              let firsts = List.nubBy (\ a b -> fst a == fst b) keyed
                  files = [ ([ l | (k', (l, _)) <- keyed, k' == k ], f) | (k, (_, f)) <- firsts ]
                  key = map (Text.pack . fst) firsts <> [candidateDisplay chosen]
              pure (Just (key, skippedCaseVariantMessage asked chosen files))

    embeddedImporter =
      (Shake.embeddedLibraryUriScheme <> ":") `Text.isPrefixOf` (fromNormalizedUri importerUri).getUri

    warnOnSkippedCaseVariant = \ case
      Nothing -> pure ()
      Just (key, msg) -> do
        fresh <- UnliftIO.atomicModifyIORef' caseSkipWarnedRef $ \ s ->
          if Set.member (modName, key) s then (s, False) else (Set.insert (modName, key) s, True)
        when fresh $
          logWith recorder Warning $ LogImportResolution msg

-- | The text of the skipped-variant warning ('resolveImportQuietly'): the
-- module asked for, the copy that was used, and each file passed over, with
-- the labels of the tiers that name it.
--
-- The reason and the fix depend on how the file's name differs, so that each
-- sentence is true:
--
--   * only in capitals, and it ends in @.l4@ (@Math.l4@ for @math@): "capital
--     letters count", and either fix works;
--   * by more than capitals (@straße.l4@ for @strasse@): "letter for letter",
--     and either fix works;
--   * in its extension (@prelude.L4@, @Math.L4@): an IMPORT names no
--     extension, so no spelling of it reaches the file; only a rename does.
skippedCaseVariantMessage :: Text -> LibraryCandidate -> [([Text], FilePath)] -> Text
skippedCaseVariantMessage modName chosen files = Text.unlines $ case files of
  [(lbls, f)]
    | not (endsInL4 f) ->
        [ "`IMPORT " <> modName <> "` did not use " <> mention lbls f
            <> ", because " <> ModuleNameCase.wrongEndingReason modName (Text.pack (takeFileName f)) <> "."
        , "It used " <> used <> " instead."
        , "To use that file, rename it to `" <> modName <> ".l4`."
        ]
    | otherwise ->
        [ "`IMPORT " <> modName <> "` did not use " <> mention lbls f
            <> ", because " <> reason f <> ": `" <> stem f
            <> "` and `" <> modName <> "` are different names."
        , "It used " <> used <> " instead."
        , "To use that file, change the IMPORT to `" <> stem f <> "`, or rename the file to `"
            <> modName <> ".l4`."
        ]
  _ ->
    [ if all (\ (_, f) -> endsInL4 f && capitalsOnly f) files
        then "`IMPORT " <> modName <> "` did not use these files, because capital letters count"
               <> " in a module name and none of them is spelled `" <> modName <> "`:"
        else "`IMPORT " <> modName <> "` did not use these files, because a module's file must be"
               <> " named exactly `" <> modName <> ".l4`, and none of them is:" ]
    <> [ "  " <> mention lbls f | (lbls, f) <- files ]
    <> [ "It used " <> used <> " instead."
       , case (all (endsInL4 . snd) files, any (endsInL4 . snd) files) of
           (True, _) ->
             "To use one of them, change the IMPORT to that file's spelling, or rename the file to `"
               <> modName <> ".l4`."
           (False, True) ->
             "To use one of them, rename it to `" <> modName
               <> ".l4`, or, if its name ends in `.l4`, change the IMPORT to its spelling."
           (False, False) ->
             "To use one of them, rename it to `" <> modName <> ".l4`."
       ]
  where
    stem = Text.pack . dropExtension . takeFileName
    endsInL4 f = takeExtension f == ".l4"
    capitalsOnly f = ModuleNameCase.differsOnlyInCapitals (stem f) modName
    reason f
      | capitalsOnly f = "capital letters count in a module name"
      | otherwise = "module names must match exactly, letter for letter"
    mention = fileInWords
    used = copyInWords modName chosen

-- | The skipped-variant warning when the file passed over is the importing
-- file itself (@Math.l4@ that writes @IMPORT math@): what is true, instead of
-- advice that would make the file import itself.
selfCaseVariantMessage :: Text -> LibraryCandidate -> FilePath -> Text
selfCaseVariantMessage modName chosen own = Text.unlines
  [ "`IMPORT " <> modName <> "` did not use `" <> Text.pack (takeFileName own)
      <> "`, which is the importing file itself: "
      <> ModuleNameCase.ownModuleDifference modName (Text.pack (dropExtension (takeFileName own)))
  , "It used " <> used <> " instead."
  , ModuleNameCase.selfImportAdvice <> " If you meant " <> used <> ", nothing needs to change."
  ]
  where
    used = copyInWords modName chosen

-- | A file, by its name and its place in words, never by its path.
fileInWords :: [Text] -> FilePath -> Text
fileInWords lbls f = "`" <> Text.pack (takeFileName f) <> "` " <> wherePhrase
  where
    -- The tier in words. When two tiers name one file, which from the CLI the
    -- project root and the importer-relative tier do, "beside the importing
    -- file" is the one a reader recognises.
    wherePhrase
      | "importer-relative" `elem` lbls = "beside the importing file"
      | otherwise = case lbls of
          ("$JL4_LIBRARY_PATH" : _) -> "in the folder JL4_LIBRARY_PATH names"
          ("project root" : _)      -> "in the project's root folder"
          ("XDG data dir" : _)      -> "in your personal library folder (the XDG data dir)"
          ("VSCode bundle" : _)     -> "in the libraries folder of the editor extension"
          _                         -> "in " <> Text.intercalate ", " lbls

-- | The copy an IMPORT used, in words.
copyInWords :: Text -> LibraryCandidate -> Text
copyInWords modName = \ case
  EmbeddedCandidate -> "the standard library's `" <> modName <> "`"
  FileCandidate lbl p -> fileInWords [lbl] p

-- | Whether a module's directives are evaluated: it typechecked, and so did
-- every module it imports, directly or not.
--
-- A module whose import has errors still typechecks against what that import
-- did provide ('success' does not depend on 'importsOk'). The import itself is
-- not evaluated ('GetLazyEvaluationDependenciesFile' needs its
-- 'SuccessfulTypeCheck', and 'evaluateOn' leaves it out of the heap), so a
-- name it supplied is not in scope at run time, and every directive that read
-- one answered with an internal error that buried the error in the import
-- (smucclaw/l4-ide#1025). So such a module is not evaluated, as a module with
-- errors of its own is not: 'EvaluateLazy' has no result for it, and the
-- commands that evaluate on top of its imports' heaps (@prove@, @coverage@ and
-- @list-exports@) refuse it ('useEvaluableTypeCheck') as they refuse a module
-- that does not typecheck. The commands that only read what the module means
-- ask for more, 'useCheckedTypeCheck': they refuse a module with an import that
-- finds no module too.
--
-- 'GetLazyEvaluationDependenciesFile' is left as it was, and still builds such
-- a module's heap without the import: jl4-service builds a deployed file's
-- environment from it ("Backend.Jl4".typecheckAndEvalBundle), and reads the
-- results of the call it wraps from it ("Backend.Jl4".evaluateModule).
evaluable :: TypeCheckResult -> Bool
evaluable tc = tc.success && tc.importsEvaluable

-- | The 'SuccessfulTypeCheck' of a module that is 'evaluable', and 'Nothing'
-- for any other.
useEvaluableTypeCheck :: NormalizedUri -> Action (Maybe TypeCheckResult)
useEvaluableTypeCheck uri = (>>= \ tc -> if evaluable tc then Just tc else Nothing) <$> use SuccessfulTypeCheck uri

-- | Whether a command may work from what a module means: it is 'evaluable',
-- and every module it imports, transitively, was found and typechecks
-- ('importsOk').
--
-- 'evaluable' is the editor's and the REPL's test, and it lets an @IMPORT@ that
-- finds no module pass: 'GetImports' leaves such an import out, so a module that
-- names nothing from it checks, and the import has its own error
-- (@import/module-not-found@). A command that reads a file and hands on what it
-- made of it (a document, a graph, an answer) would then do so for a file that
-- @l4 check@ refuses, and exit 0 (legalese/l4-ide#1485, old smucclaw/l4-ide#974).
-- So the commands refuse a module by this, as they refuse one that does not
-- typecheck.
passesCheck :: TypeCheckResult -> Bool
passesCheck tc = tc.success && importsPass tc

-- | The half of 'passesCheck' that is about the imports: they were all found and
-- check, and leave the module evaluable. For a command that accepts a module's
-- export publication refusals, which make 'success' false.
importsPass :: TypeCheckResult -> Bool
importsPass tc = tc.importsEvaluable && tc.importsOk

-- | The 'SuccessfulTypeCheck' of a module that 'passesCheck', and 'Nothing' for
-- any other.
useCheckedTypeCheck :: NormalizedUri -> Action (Maybe TypeCheckResult)
useCheckedTypeCheck uri = (>>= \ tc -> if passesCheck tc then Just tc else Nothing) <$> use SuccessfulTypeCheck uri

-- | A type-checked module evaluated on top of its imports' heaps, under the
-- configuration given: the work of 'GetLazyEvaluationDependenciesFile', which
-- passes the rules' own. The REPL's @:trace@ and @:traceascii@ call it with a
-- configuration that traces every directive, so that a line written as
-- @#EVAL@ or @#ASSERT@ shows its trace (decided by Claude 2026-11-21, pending Meng's review); that result is not
-- cached. Each import is evaluated once, by the rule, under the rules'
-- configuration, either way.
evaluateOn :: EvaluateLazy.EvalConfig -> [ImportResult] -> TypeCheckResult -> Action (EvaluateLazy.Environment, [EvaluateLazy.EvalDirectiveResult])
evaluateOn cfg imports tcRes = do
    deps    <- fmap catMaybes $ uses GetLazyEvaluationDependenciesFile $ map (.moduleUri) imports
    let environment = mconcat (fst <$> deps)
        -- the modules this one imports, transitively and once each (a diamond of
        -- imports would otherwise list a module once per path): the JSON decoder
        -- fills an absent field of a record declared in any of them from its
        -- DECLARE (T1b)
        importedModules = go Map.empty tcRes.dependencies
          where
            go seen [] = Map.elems seen
            go seen (d : ds) =
              let MkModule _ depUri _ = d.module'
              in if Map.member depUri seen
                   then go seen ds
                   else go (Map.insert depUri d.module' seen) (d.dependencies <> ds)
    (ownEnv, ownDirectives) <- liftIO (EvaluateLazy.execEvalModuleWithEnvAndImports cfg tcRes.entityInfo environment (concatMap EvaluateLazy.moduleDeclares importedModules) tcRes.module')
    pure (ownEnv <> environment, ownDirectives)

-- | The modules a file imports that resolved to nothing, by bare name, in the
-- order they are written, each once.
--
-- 'GetImports' reports an unresolvable IMPORT as a diagnostic and leaves it out
-- of its result, so what it did not resolve is what the file declares minus
-- what it returned. The names are computed the way 'GetImports' computes them,
-- so the two cannot disagree about which module an IMPORT names. A file that
-- does not parse has declared nothing and yields @[]@: its own error is the
-- one to read.
--
-- For a host that must say so when an uploaded bundle imports something it
-- does not carry (jl4-service), where the diagnostic itself is not in reach.
unresolvedImports :: NormalizedUri -> Action [Text]
unresolvedImports uri = do
  mProg <- use GetParsedAst uri
  mResolved <- use GetImports uri
  pure $ case (mProg, mResolved) of
    (Just prog, Just resolved) ->
      let resolvedNames = Set.fromList (map (moduleBaseName . (.importName)) resolved)
       in List.nub
            [ n
            | n <- foldTopDecls declaredImport prog
            , not (Set.member n resolvedNames)
            ]
    _ -> []
  where
    declaredImport :: TopDecl Name -> [Text]
    declaredImport = \ case
      Import _ (MkImport _ n _) -> [moduleBaseName n]
      _ -> []
    moduleBaseName :: Name -> Text
    moduleBaseName n = Text.pack $ takeBaseName $ Text.unpack $ rawNameToText $ rawName n

-- | The imports of a file that name another module, in the order they are
-- written: 'GetImports' (which leaves out an IMPORT that resolved to nothing,
-- see 'unresolvedImports') without an IMPORT of the file itself.
-- 'GetLazyEvaluationDependenciesFile' evaluates these. 'GetTypeCheckDependencies'
-- leaves a self-import unchecked, but keeps it in its list with no typecheck,
-- so that 'importsOk' counts it.
--
-- 'CheckModule' and 'GetLazyEvaluationDependenciesFile' are keyed by file
-- alone, so reading a self-import as a dependency would be a cycle in the
-- engine's own keys. 'GetImportEdges' reports the self-import on the IMPORT,
-- and a module on a ring has no typecheck ('onImportRing'), so evaluating one
-- stops there, before it follows any import.
dependencyImports :: NormalizedUri -> Action [ImportResult]
dependencyImports uri = filter (\r -> r.moduleUri /= uri) <$> use_ GetImports uri

-- | The rules of a session that may use every tier of the library ladder: the
-- CLI, the REPL and the language server. See 'LibraryScope'.
jl4Rules :: EvaluateLazy.EvalConfig -> FilePath -> Recorder (WithPriority Log) -> Rules ()
jl4Rules = jl4RulesIn AmbientLibraries

jl4RulesIn :: LibraryScope -> EvaluateLazy.EvalConfig -> FilePath -> Recorder (WithPriority Log) -> Rules ()
jl4RulesIn = jl4RulesWith realLibraryProbe

-- | 'jl4RulesIn' resolving imports through the given probe, whose listings the
-- session keeps ('cachedListingWith'): a test that counts the folders the rules
-- read gives it a probe that counts.
jl4RulesWith :: LibraryProbe -> LibraryScope -> EvaluateLazy.EvalConfig -> FilePath -> Recorder (WithPriority Log) -> Rules ()
jl4RulesWith probe scope evalConfig rootDirectory recorder = do
  -- The files a host has made stand in for another importer (jl4-repl's).
  addIdeGlobal . ImporterStandIns =<< UnliftIO.newIORef Map.empty
  -- Session-scoped memory for 'resolveImportShared''s shadow warning, so a
  -- given shadow configuration is reported once, not on every re-resolution.
  shadowWarnedRef <- UnliftIO.newIORef Set.empty
  -- ...for the skipped-variant warning, likewise (smucclaw/l4-ide#1080)...
  caseSkipWarnedRef <- UnliftIO.newIORef Set.empty
  -- ...and for its not-found warning, which two rules would otherwise each print.
  notFoundWarnedRef <- UnliftIO.newIORef Set.empty
  -- Folder listings, shared by every import the session resolves and kept
  -- while their folder is unchanged ('cachedListingWith').
  listings <- newListingCache
  let resolveImport :: NormalizedUri -> String -> Action ImportOutcome
      resolveImport = resolveImportShared
        probe { probeListing = cachedListingWith getPOSIXTime probe.probeListing listings }
        recorder shadowWarnedRef caseSkipWarnedRef notFoundWarnedRef scope rootDirectory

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
            -- Each error keeps its 'PError' as the diagnostic's typed source
            -- (as 'checkErrorToDiagnostic' does for 'CheckErrorWithContext'
            -- below), so 'outOfScopeDeclarationQuickFix''s sibling in
            -- "LSP.L4.Handlers" can find a confusable-character error's
            -- structured 'Lexer.fixes' again via @messageOfL \@PError@.
            let mk pErr = mkFileDiagnosticWithSource uri (mkParseErrorDiagnostic pErr) pErr
            pure (toList (fmap mk errs), Nothing)
          Right ts -> do
            -- The NBSP lint: a warning, never blocking, for a no-break space
            -- (U+00A0) sitting inside ordinary whitespace — the lexer accepts
            -- it silently (`Data.Char.isSpace` is true for it) and layout
            -- still works, so this is advisory only (CLAUDE.md task: "Swift
            -- treats it as a warning, and so do we").
            let nbspRanges =
                  [ range
                  | pt <- ts
                  , Lexer.TSpaces (Lexer.TSpace txt) <- [Lexer.computedPayload pt]
                  , range <- SP.nbspHitsInToken uri pt.range.start txt
                  ]
                mk range = mkFileDiagnosticWithSource uri (mkNbspLintDiagnostic range) (MkNbspLint range)
                -- An annotation line this version of L4 cannot use (an unknown
                -- name, or a known one without the form it needs) is trivia to
                -- the parser (see 'Lexer.TIgnoredAnnotation'); this is the
                -- only place it is mentioned. A warning, so the rest of the
                -- file is still checked and highlighted.
                ignoredAnnotation a = mkFileDiagnosticWithSource uri (mkIgnoredAnnotationDiagnostic a) a
                -- The redundant-@lang hint: a module that declares nothing is
                -- English (R-M2), so `@lang en` can go. A hint, below the NBSP
                -- lint's warning: it exists so that a stale skill or generator
                -- cannot quietly put the line back, and it changes nothing
                -- about exit codes or evaluation.
                langHints = map (mkSimpleFileDiagnostic uri . mkRedundantLangEnHint) (Parser.redundantLangEnRanges ts)
            pure (map mk nbspRanges <> map ignoredAnnotation (IA.ignoredAnnotations ts) <> langHints, Just (ts, contents))

  define shakeRecorder $ \GetImportEdges uri -> do
    use GetParsedAst uri >>= \ case
      Nothing -> pure ([], Just [])
      Just prog -> do
        let extractImport :: TopDecl Name -> [(Maybe SrcRange, Name)]
            extractImport = \case
              Import _ (MkImport a n _) -> [(rangeOf a, n)]
              _ -> []
            resolveEdge (range, n) = do
              let modName = takeBaseName $ Text.unpack $ rawNameToText $ rawName n
              outcome <- resolveImport uri modName
              pure (fmap (\u -> (range, u)) outcome.importUri)
        edges <- catMaybes <$> traverse resolveEdge (foldTopDecls extractImport prog)
        let selfImportDiags =
              [ mkSimpleFileDiagnostic uri
                  (mkSimpleDiagnostic "import/self-import" "import" "This IMPORT names the file it is in. A file cannot import itself." (fromSrcRange <$> range))
              | (range, target) <- edges
              , target == uri
              ]
        pure (selfImportDiags, Just edges)

  define shakeRecorder $ \GetParsedAst uri -> do
    (tokens, contents) <- use_ GetLexTokens uri
    -- The parse needs nothing but the module's own tokens: which names in a
    -- phrase are words of mixfix rules, its own or its imports', the type
    -- checker decides ('L4.TypeCheck.Phrase').
    case Parser.execProgramParserForTokens uri contents tokens of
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

        -- 'Nothing' for an import that did not resolve: it contributes its
        -- diagnostic and no 'ImportResult' at all. Until #971 this handed back
        -- the IMPORTING module's own URI, which made the module appear to
        -- import itself: every unresolvable import also produced "Your module
        -- depends on itself", and in a CLI run that message was printed more
        -- often than the one that says what is actually wrong. Dropping the
        -- entry leaves the downstream rules with nothing to load, which is the
        -- truth; the error is already reported here.
        mkImportUri (range, modName, outcome) = case outcome.importUri of
          Just u ->
            -- The skipped-variant warning (#1080), on the IMPORT that passed
            -- the file over, so that an editor lists it with the problems;
            -- the log line reaches only its output channel.
            pure (Maybe.maybeToList (skippedVariantDiagnostic range <$> outcome.skippedCaseVariantWarning), Just u)
          Nothing -> do
            -- One line per location, in probe order, deduped by the FILE rather
            -- than by the spelling: see 'dedupeTriedLocations', which is where
            -- both of those properties are argued and unit-tested. The embedded
            -- tier is in 'libTried' at its own rank (tier 4 of the ladder), not
            -- appended after everything else as it was until 2026-09-21: a list
            -- that says it is in the order things were tried has to be.
            allPaths <- liftIO $ triedLocations outcome
            -- The case hint (#1080), second because it is the line that says
            -- what to type; present only when a module of nearly that name
            -- exists, so every other not-found message is byte-for-byte as
            -- before.
            -- When the only near match is the importing file itself, the line
            -- says that instead of offering it.
            let caseHint =
                  Maybe.maybeToList
                    (ModuleNameCase.caseVariantHint (Text.pack modName) outcome.caseVariantNames
                      <|> (ModuleNameCase.selfImportHint (Text.pack modName) =<< outcome.ownModuleVariant))
                  -- A file such as @rates.L4@ that no IMPORT can reach: the
                  -- line after, which says to rename it.
                  <> Maybe.maybeToList
                    (ModuleNameCase.wrongEndingHint (Text.pack modName) outcome.caseVariantNames)
                diag = mkSimpleFileDiagnostic uri
                  $ mkSimpleDiagnostic
                    "import/module-not-found"
                    (fromNormalizedUri uri).getUri
                    (Text.unlines $
                      [ "I could not find a module with this name: " <> Text.pack modName ]
                      <> caseHint <>
                      [ "Nothing it defines is in scope here; names you expected from it are reported as undefined."
                      , "I have tried the following locations:"
                      , Text.intercalate ",\n" allPaths
                      ])
                    (fromSrcRange <$> range)
            pure ([diag], Nothing)

        -- The same text as the log line, at Warning, over the IMPORT. One code
        -- for every wording, the importing file's own included.
        skippedVariantDiagnostic range msg = mkSimpleFileDiagnostic uri Diagnostic
          { _range = srcSpanToLspRange (fromSrcRange <$> range)
          , _severity = Just LSP.DiagnosticSeverity_Warning
          , _code = diagnosticCode "import/case-variant-skipped"
          , _codeDescription = diagnosticCodeDescription "import/case-variant-skipped"
          , _source = Just "import"
          , _message = msg
          , _tags = Nothing
          , _relatedInformation = Nothing
          , _data_ = Nothing
          }

        mkDiagsAndImports :: TopDecl Name -> Ap Action [([FileDiagnostic], Maybe ImportResult)]
        mkDiagsAndImports = \ case
          Import _a i@(MkImport _ n _) -> Ap do
            (r, modName, outcome) <- mkImportPath i
            (diag, mu) <- mkImportUri (r, modName, outcome)
            pure [(folderIgnoredDiagnostic r n modName <> diag, MkImportResult n r <$> mu)]
          _ -> pure []

        -- A folder in front of the module name, as in IMPORT `rules/helpers`,
        -- is dropped by 'mkImportPath' ('takeBaseName'), so the IMPORT gets
        -- whichever module of that name the search finds first, which may be
        -- another file, and until 2026-12-04 nothing said so. Importing by
        -- path is not built (smucclaw/l4-ide#1036; the parked draft
        -- legalese/l4-ide#748 builds it, and would replace this warning). A
        -- Warning, not an Error, so a flat upload that relies on the cut
        -- still checks and deploys. It is raised here only:
        -- 'GetImportEdges' and 'unresolvedImports' read the same IMPORT and
        -- would repeat it. It is raised whether or not the
        -- shortened name resolves, and the not-found error beside it is
        -- unchanged. The message does not say the folder is skipped: for
        -- `./helpers` the folder is the importer's own, which the search
        -- covers anyway. Only a folder is reported; an extension or a dot
        -- that 'takeBaseName' also drops is not, and neither is a name that
        -- ends in a folder separator, which shortens to nothing and gets only
        -- the not-found error. Decided by Claude 2026-12-04, pending Meng's
        -- review, as are the code and the wording.
        folderIgnoredDiagnostic :: Maybe SrcRange -> Name -> String -> [FileDiagnostic]
        folderIgnoredDiagnostic range n modName =
          [ mkSimpleFileDiagnostic uri Diagnostic
              { _range = srcSpanToLspRange (fromSrcRange <$> range)
              , _severity = Just LSP.DiagnosticSeverity_Warning
              , _code = diagnosticCode "import/folder-ignored"
              , _codeDescription = diagnosticCodeDescription "import/folder-ignored"
              , _source = Just "import"
              , _message = Text.unlines
                  [ "This IMPORT is read as `" <> m <> "`: L4 ignores the folder `" <> Text.pack (takeDirectory written) <> "` in front of the module name, and looks for `" <> m <> "` where it looks for any module."
                  , "Importing from a folder is not built yet."
                  , "Write the IMPORT with the module name alone, `" <> m <> "`, and keep `" <> m <> ".l4` in the project's root folder or beside the importing file."
                  ]
              , _tags = Nothing
              , _relatedInformation = Nothing
              , _data_ = Nothing
              }
          | takeFileName written /= written
          , not (null modName)
          ]
          where
            written = Text.unpack (rawNameToText (rawName n))
            m = Text.pack modName


    prog <- use_ GetParsedAst uri
    (diags, imports) <- fmap unzip $ getAp $ foldTopDecls mkDiagsAndImports prog
    pure (concat diags, Just (Maybe.catMaybes imports))

  define shakeRecorder $ \GetTypeCheckDependencies uri -> do
    imports <- use_  GetImports uri
    -- An import that resolves to this file is the file importing itself
    -- ('GetImportEdges' reports that; 'GetImports' leaves out an IMPORT that
    -- finds no module, and reports it). It is not typechecked:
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
    -- An IMPORT that finds no module is left out of 'importResults'
    -- ('GetImports'), and is no module this one imports that was found.
    unfound      <- unresolvedImports uri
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
          -- An IMPORT of the file itself is reported on that IMPORT by
          -- 'GetImportEdges'.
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
          , constBodies = cState.constBodies
            -- Carry the dependency's section paths across the import boundary
            -- (mirrors 'L4.Import.Resolution.combineResolvedImports'; the two
            -- merge sites must not drift). 'Unique' embeds its module, so the
            -- keys are disjoint. Read only by 'sectionQualified': the proximity
            -- readers test the module URI first, so imported candidates remain
            -- co-equal for overload resolution (spec §5.5, FIX C).
          , sectionPaths = Map.union cState.sectionPaths tcRes.sectionPaths
          , deferredChoices = 0
          , plural = False
          , bindLog = []
          , bindLogLen = 0
          , overloadedCallees = Map.empty
          , openedPhraseReads = Set.empty
          , openedCaptures = []
          , libraryChoices = []
          , builtinChoices = []
          , defaultedBuiltins = []
          , deferralMemo = Nothing
          , keptNames = Map.empty
          }
        -- NOTE: tcRes.entityInfo is already zonked (the final substitution is
        -- applied when the TypeCheckResult is built below), as
        -- 'unionImportedCheckEnv' requires.
        unionCheckEnv cEnv tcRes =
          TypeCheck.unionImportedCheckEnv cEnv tcRes.environment tcRes.entityInfo tcRes.mixfixRegistry tcRes.operatorInputs tcRes.implicitReaders tcRes.inputDefaults tcRes.untypedAssumeReaders
        -- NOTE: we don't want to leak the inference variables from the substitution
        initCheckState = set #substitution Map.empty $ foldl' unionCheckStates TypeCheck.initialCheckState dependencies
        initCheckEnv = foldl' unionCheckEnv (set #listCaps evalConfig.listCaps (TypeCheck.initialCheckEnv uri)) dependencies
        checked = TypeCheck.doCheckProgramWithDependencies initCheckState initCheckEnv parsedAndAnnotated
        -- A program that carries a request (@l4 batch@, the service's wrapper
        -- path: 'EvaluateLazy.requestRecord') is the author's own source,
        -- printed again, with a wrapper written by a tool after it, and the
        -- wrapper declares its inputs' @TYPICALLY@ defaults in text the author
        -- never wrote. The errors that say @TYPICALLY@ and @WITHAL@ have been
        -- removed belong to the author's file, which reports them when it is
        -- checked on its own (@l4 check@, the editor), so they are dropped
        -- here: otherwise they would reach a row's @diagnostics@ or a service
        -- error twice over, about text nobody wrote, and fail a request that
        -- the author's file did not fail. The author's own file is checked by
        -- @l4 batch@ with no request set (Step 2 of its command), and by the
        -- service when a file is deployed, so it reports them there. A filter here,
        -- where the diagnostics are made, and not one in each consumer, so that
        -- no consumer has to know of it. (Decided by Claude 2026-12-26, pending
        -- Meng's review.)
        --
        -- jl4-service restores a deployment stored by an earlier build, which
        -- may hold an IMPORT below a section heading, with
        -- 'EvaluateLazy.allowImportsUnderHeadings' set, and logs a warning
        -- for each such IMPORT instead ('DeploymentLoader'). The error is
        -- left out here too, before 'success' is worked out, so that the
        -- module, and every module that imports it, checks as it did before
        -- the error existed. The IMPORT is not read either way. The two
        -- conditions are independent.
        dropped e = (Maybe.isJust evalConfig.requestRecord && TypeCheck.isTypicallyRemoval e)
          || (evalConfig.allowImportsUnderHeadings && TypeCheck.isImportUnderHeading e)
        result
          | Maybe.isJust evalConfig.requestRecord || evalConfig.allowImportsUnderHeadings =
              checked { TypeCheck.errors = filter (not . dropped . (.kind)) checked.errors }
          | otherwise = checked
        -- NOTE: only 'SError' diagnostics count against 'success'; 'SInfo' and
        -- 'SWarn' (e.g. exhaustiveness/redundancy warnings) are non-fatal.
        -- All diagnostics are still published to the editor below regardless
        -- of this partition — it decides which go to 'infos' and which to 'errors'.
        (infos, errors) = partition ((/= TypeCheck.SError) . TypeCheck.severity) result.errors
    pure $ if onRing then (importDiags, Nothing) else
      -- 'nlgMap' stays unbuilt until hover asks (see the NFData instance). The
      -- two things it is built from are taken out of 'result' now, so that the
      -- rest of 'result' is not kept alive until then.
      let !checkedProgram = result.program
          !checkerNlgMap = result.nlgMap
      in ( importDiags <> fmap (checkErrorToDiagnostic >>= mkFileDiagnosticWithSource uri) result.errors
      , Just TypeCheckResult
        { module' = result.program
        , substitution = result.substitution
        , environment = result.environment
        , entityInfo = applyFinalSubstitution result.substitution uri result.entityInfo
        , success = null errors
        , infos
        , errors  -- Include actual errors (OutOfScopeError etc.) for implicit ASSUME extraction
        , infoMap = result.infoMap
        , nlgMap = outputNlgMap checkedProgram checkerNlgMap
        , scopeMap = result.scopeMap
        , descMap = result.descMap
        , dependencies = closeDependencies dependencies
        , importsOk = null unfound && all (\(_, mTc) -> maybe False (\tc -> tc.success && tc.importsOk) mTc) importResults
        , importsEvaluable = all (\(_, mTc) -> maybe False (\tc -> tc.success && tc.importsEvaluable) mTc) importResults
        , mixfixRegistry = result.mixfixRegistry
        , sectionPaths = result.sectionPaths
        , operatorInputs = result.operatorInputs
        , implicitReaders = result.implicitReaders
        , untypedAssumeReaders = result.untypedAssumeReaders
        , inputDefaults = result.inputDefaults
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
            errs = Export.checkExports (Shape.shapeEnvFromDeclares declares tcRes.entityInfo) (map (.module') (transitiveDependencies tcRes)) tcRes.module'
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
  -- shares its one heap, as everything above a module in a chain always did.
  -- It shares it to copy: each directive of an importer evaluates over its own
  -- copy of the imports' heap ('EvaluateLazy.forEachDirectiveFreshHeap',
  -- smucclaw\/l4-ide#1116), so a thunk one directive forces is not forced for
  -- another, of that importer or of any other, and no directive forces the
  -- shared heap. (Before #1116 it did, and a thunk forced from one importer was
  -- forced for all of them.) Two threads forcing one thunk at once, which the
  -- NOTE above 'evalRef' allows for, does not arise between the directives of
  -- two importers, since each forces a copy.
  define shakeRecorder $ \GetLazyEvaluationDependenciesFile f -> do
    imports <- dependencyImports f
    tcRes   <- use_  SuccessfulTypeCheck f
    -- A caller that shows the directives of one module only has the others
    -- evaluated with no trace ('EvaluateLazy.traceOnlyIn'): collecting a trace
    -- nobody reads costs time and memory in proportion to the work the
    -- directive does.
    let moduleConfig = case evalConfig.traceOnlyIn of
          Just entry | entry /= f -> evalConfig { EvaluateLazy.tracePolicy = cliDefaultPolicy }
          _                       -> evalConfig
        -- A caller that wants the directives of its entry module and no
        -- other's has the others evaluated for their declarations alone
        -- ('EvaluateLazy.directivesOnlyIn'), so that nothing a library does
        -- when it is loaded is done.
        tcRes' = case evalConfig.directivesOnlyIn of
          Just entry | entry /= f -> tcRes { module' = filterEveryDirective tcRes.module' }
          _                       -> tcRes
    ([],) . Just <$> evaluateOn moduleConfig imports tcRes'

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

    -- | The NBSP lint's diagnostic: a warning (never an error — the lexer
    -- accepts a no-break space in whitespace today, and keeps doing so; this
    -- is advisory only), sourced "linter" like 'mkAndOrLintWarning'.
    mkNbspLintDiagnostic :: SrcRange -> Diagnostic
    mkNbspLintDiagnostic range =
      Diagnostic
        { _range = srcRangeToLspRange (Just range)
        , _severity = Just LSP.DiagnosticSeverity_Warning
        , _code = Nothing
        , _codeDescription = Nothing
        , _source = Just "linter"
        , _message = "non-breaking space (U+00A0) used where a normal space was expected — this usually comes from pasted text; replace it with an ordinary space."
        , _tags = Nothing
        , _relatedInformation = Nothing
        , _data_ = Nothing
        }

    mkIgnoredAnnotationDiagnostic :: IA.IgnoredAnnotation -> Diagnostic
    mkIgnoredAnnotationDiagnostic a =
      Diagnostic
        { _range = srcRangeToLspRange (Just a.range)
        , _severity = Just LSP.DiagnosticSeverity_Warning
        , _code = Nothing
        , _codeDescription = Nothing
        , _source = Just "lexer"
        , _message = IA.ignoredAnnotationMessage a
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
    evalLazyResultToDiagnostic r@(EvaluateLazy.MkEvalDirectiveResult range res _mtrace _ledger _notes _ _ _) = do
      Diagnostic
        { _range = srcRangeToLspRange range
        , _severity =
            case res of
              -- A refusal is a designed outcome, not a defect: Warning, so it
              -- is visible without reading as a broken program. Every corpus
              -- refusal (a commencement floor, an unmodelled arm) would
              -- otherwise squiggle red in the editor.
              EvaluateLazy.Assertion (EvaluateLazy.Refused _)        -> Just LSP.DiagnosticSeverity_Warning
              EvaluateLazy.Reduction (EvaluateLazy.ReducedRefused _) -> Just LSP.DiagnosticSeverity_Warning
              EvaluateLazy.Assertion EvaluateLazy.Fails              -> Just LSP.DiagnosticSeverity_Error
              EvaluateLazy.Assertion (EvaluateLazy.FailsBecause _)   -> Just LSP.DiagnosticSeverity_Error
              EvaluateLazy.Assertion (EvaluateLazy.Errored _)        -> Just LSP.DiagnosticSeverity_Error
              EvaluateLazy.Reduction (EvaluateLazy.ReducedErrored _) -> Just LSP.DiagnosticSeverity_Error
              -- as the Stuck it used to be (UNKNOWN-EVALUATION-SPEC §4.7.4)
              EvaluateLazy.Assertion (EvaluateLazy.Undetermined _)        -> Just LSP.DiagnosticSeverity_Error
              EvaluateLazy.Reduction (EvaluateLazy.ReducedUndetermined _) -> Just LSP.DiagnosticSeverity_Error
              -- one arm each, no wildcard, so a new outcome must choose
              -- (UNKNOWN-EVALUATION-SPEC §4.7.4, U1b)
              EvaluateLazy.Assertion EvaluateLazy.Holds              -> Just LSP.DiagnosticSeverity_Information
              EvaluateLazy.Reduction (EvaluateLazy.Reduced _)        -> Just LSP.DiagnosticSeverity_Information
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
          -- A deprecation warning is tagged so that editors render the retired
          -- spelling the way they render any other deprecated one (typically
          -- struck through), on top of the warning squiggle. The spellings being
          -- retired: ASSUME, EXACTLY in a regulative action (R3 of
          -- specs/todo/PATTERN-REFERENCE-RULE-SPEC.md), and the old names of
          -- two built-ins, `IS INTEGER` and `WAIT UNTIL` (Note [Renamed
          -- built-ins] in L4.TypeCheck.Environment), and THE INSTANT, now
          -- THE TIME OF THE ACTION.
        , _tags = case checkError.kind of
            TypeCheck.CheckWarning (TypeCheck.DeprecatedAssume {}) -> Just [LSP.DiagnosticTag_Deprecated]
            TypeCheck.CheckWarning (TypeCheck.DeprecatedExactly {}) -> Just [LSP.DiagnosticTag_Deprecated]
            TypeCheck.CheckWarning (TypeCheck.RenamedBuiltin {})    -> Just [LSP.DiagnosticTag_Deprecated]
            TypeCheck.CheckWarning (TypeCheck.RenamedLifecycleNoun {}) -> Just [LSP.DiagnosticTag_Deprecated]
            _                                                      -> Nothing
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
  -- 'roundTrippingFileUri' rather than 'filePathToUri': @dir@ is the CLI's root
  -- directory, which is @"."@ when the entry file is named relatively, so a
  -- non-ASCII filename here would be listed under a URI nothing can read back.
  traverse roundTrippingFileUri $ filter ((== ".l4") . takeExtension) files


rangeOfResolveWarning :: Resolve.Warning -> LSP.Range
rangeOfResolveWarning = srcSpanToLspRange . annotationWarningSpan

-- ----------------------------------------------------------------------------
-- The nlg map hover reads
-- ----------------------------------------------------------------------------

-- | The type checker's 'TypeCheck.NlgMap', restamped to where the projections
-- read each herald, so hover shows what @l4 nlg@ and @l4 render@ print.
--
-- The type checker records a herald at the node it is attached to. For a herald
-- written after a rule head's INPUT that is the input, but the projections read
-- it as the RULE's sentence ('promoteHeadInputNlg', smucclaw\/l4-ide#972). Ruled
-- 2026-09-26 on smucclaw\/l4-ide#979: hover shows the output meaning, so
-- hovering the rule shows the sentence and hovering the input shows no gloss.
--
-- The decision is not re-made here. 'promoteHeadInputNlg' runs over the module,
-- and every defining name whose herald it changed is restamped at that name's
-- range. A herald in the @GIVEN@ is left where it is because the promotion
-- leaves it alone (smucclaw\/l4-ide#977). The zip is aligned because the
-- promotion only rewrites the annotations of 'Resolved' nodes and never the
-- tree's shape.
outputNlgMap :: Module Resolved -> TypeCheck.NlgMap -> TypeCheck.NlgMap
outputNlgMap m nlgs = foldl' restamp nlgs moved
 where
  resolveds = toListOf (gplate @Resolved)
  moved =
    [ (range, after)
    | (Def _ n, Def _ n') <- zip (resolveds m) (resolveds (promoteHeadInputNlg m))
    , let after = n' ^. annoOf % annNlg
    , n ^. annoOf % annNlg /= after
    , Just range <- [rangeOf n]
    ]
  restamp acc (range, mnlg) =
    let iv = IV.srcRangeToInterval range
    in  maybe id (IV.insert iv) mnlg (IV.deleteInterval iv acc)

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
