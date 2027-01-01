-- | Types needed during the scope and type checking phase.
{-# LANGUAGE CPP #-}
{-# LANGUAGE UndecidableInstances #-}
module L4.TypeCheck.Types where

import Base
#if defined(SERIALISE_ENABLED)
import Codec.Serialise (Serialise)
#endif
import qualified Optics
import L4.Annotation (HasSrcRange(..), HasAnno(..), AnnoExtra, AnnoToken, annoExtra, emptyAnno)
import L4.Limits (Limits)
import L4.Lexer (PosToken)
import L4.Lint.NotReach (NotReachSite (..))
import L4.Parser.SrcSpan (SrcRange(..), SrcPos)
import L4.Syntax
import L4.TypeCheck.With
import qualified L4.Utils.IntervalMap as IV
import L4.Mixfix (MixfixInfo(..))
import qualified Base.Set as Set

import Control.Applicative
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Generics.SOP as SOP
import Optics.Core (gplate, traverseOf, (%), (?~))
import Control.Exception (throw, Exception)

type Environment  = Map RawName [Unique]
type EntityInfo   = Map Unique (Name, CheckEntity)
type Substitution = Map Int (Type' Resolved)
type RangeMap     = IV.IntervalMap SrcPos
type InfoMap      = RangeMap Info
type ScopeMap     = RangeMap (Environment, EntityInfo)
type NlgMap       = RangeMap Nlg
type DescMap      = RangeMap Text

-- | Note that 'KnownType' does not imply this is a new generative type on its own,
-- because it includes type synonyms now. For type synonyms primarily, we also store
-- the arguments, so that we can properly substitute when instantiated.
--
data CheckEntity =
    KnownType Kind [Resolved] (Maybe (Type' Resolved))
  | KnownTerm (Type' Resolved) TermKind
  | KnownSection (Section Resolved)
  | KnownTypeVariable
  deriving stock (Eq, Generic, Show)
  deriving anyclass (NFData)

#if defined(SERIALISE_ENABLED)
deriving anyclass instance Serialise CheckEntity
#endif

data CheckState =
  MkCheckState
    { substitution :: !Substitution
    , supply       :: !Int
    , infoMap      :: !InfoMap
    , scopeMap     :: !ScopeMap
    , nlgMap       :: !NlgMap
    , descMap      :: !DescMap
    , plural :: !Bool
    -- ^ This outcome stands for TWO OR MORE viable outcomes of the search that
    -- nothing after it can tell apart ('mergeAlike'), kept as one so that the
    -- rest of the check runs once instead of once per outcome. Everything
    -- that counts viable outcomes counts it as two ('outcomeWeight'): 'prune',
    -- 'softprune' and 'forkWithLazyFallback'. An outcome derived from a
    -- plural one is plural too: each of those three runs its own search
    -- without the flag it was entered with ('fromEntry'), so that it counts
    -- only the merges of that search, and puts the flag back on what it
    -- returns ('backToEntry').
    , bindLog :: ![Int]
    -- ^ The inference variables bound so far, latest first ('bindInfVar'), and
    -- how many ('bindLogLen'). The bindings an outcome made since an earlier
    -- state are a prefix of the log, which is how 'stateKey' finds them
    -- without comparing two substitutions in full.
    , bindLogLen :: !Int
    }
  deriving stock (Generic)

data CheckErrorWithContext =
  MkCheckErrorWithContext
    { kind    :: !CheckError
    , context :: !CheckErrorContext
    }
  deriving stock (Eq, Generic, Show)
  deriving anyclass (NFData)

data CheckError =
    OutOfScopeError Name (Type' Resolved) (Maybe ImportedUnder)
    -- ^ A name that nothing in scope defines, the type its use gives it, and,
    -- where a module imported under another § heading defines it, that import.
  | KindError Kind [Type' Name]
  | TypeMismatch ExpectationContext (Type' Resolved) (Type' Resolved) -- expected, given
  | InconsistentNameInSignature Name (Maybe Name)
  | InconsistentNameInAppForm Name (Maybe Name)
  | ClausePatternCountMismatch (Maybe SrcRange) Name Int Int
    -- ^ The clauses of a multi-clause group have a different number of
    -- patterns than its GIVEN names inputs ('L4.TypeCheck.clauseInputsAgainstGiven').
    -- Carries the first clause's head range, the group's name, the number of
    -- patterns in each clause, and the number of inputs the GIVEN names.
  | ExportedClausesWithoutGiven (Maybe SrcRange) Name
    -- ^ An @\@export@ed definition written as clauses with patterns, one
    -- clause or several, with no GIVEN to name its inputs
    -- ('L4.TypeCheck.refuseExportedClausesWithoutGiven'). Carries the range of
    -- the @\@export@ and the definition's name.
  | DefinitionInMixfixForm (Maybe SrcRange) Text Name
    -- ^ A definition written the way a mixfix rule in scope is written, with
    -- a name where the rule has an input that its GIVEN does not name
    -- ('L4.TypeCheck.refuseDefinitionsInMixfixForm'). Carries the
    -- definition's range, the rule's form, and the name.
  | ClauseInMixfixForm (Maybe SrcRange) Text
    -- ^ A clause written the way a mixfix rule in scope is written
    -- ('L4.TypeCheck.refuseDefinitionsInMixfixForm'). Carries the clause's
    -- range and the rule's form.
  | NonDistinctError NonDistinctContext [[Name]]
  | AmbiguousTermError Name [(Resolved, Type' Resolved)] (Maybe ImportedUnder)
    -- ^ The options in scope, and the import under another § heading that has
    -- a further one, if there is one ('ImportedUnder').
  | AmbiguousOperatorError Text
  | AmbiguousTypeError Name [(Resolved, Kind)]
  | InternalAmbiguityError
  | IncorrectArgsNumberApp Resolved Int Int -- expected, given
  | IllegalApp Resolved (Type' Resolved) Int
  | IllegalAppNamed Resolved (Type' Resolved)
  | IncompleteAppNamed Resolved [OptionallyNamedType Resolved]
  | CheckInfo (Type' Resolved) (Maybe SrcRange)
  | CheckWarning CheckWarning
  | IllegalTypeInKindSignature (Type' Resolved)
  | MissingEntityInfo Resolved
  | DesugarAnnoRewritingError (Expr Name) HoleInfo
  | AmbiguousPhrase Text Text
    -- ^ A phrase that reads more than one way ('L4.TypeCheck.Phrase'): two of
    -- its readings, bracketed.
  | UnreadablePhrase [RawName] [RawName]
    -- ^ A phrase that reads no way: the rules in scope that have words in it,
    -- and the names in it that a nearer binding hides as words of them.
  | CyclicComputedFields Name [Name]
    -- ^ Circular dependency between computed fields (record name, cycle of field names)
  | CyclicTypeSynonyms [Name]
    -- ^ Circular dependency between type synonym declarations (cycle members)
  | SynonymExpansionLimit Int Resolved
    -- ^ Comparing two types followed this many type synonyms in a row and
    -- stopped at the one given, which still stands for another type. The
    -- types are not known to differ, so this is not a 'TypeMismatch'. See
    -- 'L4.TypeCheck.Unify.synonymExpansionFuel'.
  | SuppliedComputedField Name
    -- ^ Tried to supply a computed field in a record constructor (field name)
  | NotReachesConnective NotReachSite
    -- ^ A written @NOT@ whose operand contains a bare @AND@\/@OR@\/@IMPLIES@
    -- on the @NOT@'s own line: @NOT a AND b@, or @NOT (a) AND b@. Both read
    -- as @NOT (a AND b)@, which is silently not what most readers take them
    -- to say (ruling R-NOT-1; specs/as-built/not-reach.md). See 'L4.Lint.NotReach'.
  | ActionPatternReference Name Name
    -- ^ R5 of @specs\/todo\/PATTERN-REFERENCE-RULE-SPEC.md@: a bare name in an
    -- ARGUMENT slot of a regulative action was read as a reference (R1) to
    -- something that is not a lexical local — a same-module top-level, an
    -- @ASSUME@d term, or an imported name. It is a notice and asks the drafter
    -- for nothing: severity 'SInfo'.
    --
    -- Its job is the one thing a marker-free design cannot otherwise make
    -- loud — a top-level name added LATER capturing what used to be a
    -- wildcard. Lexical locals do not draw it (that reading is unambiguous),
    -- nor do constructors, nor the action HEAD ('AtActionHead').
    --
    -- Arguments: the name as written in the pattern, and the referent's
    -- defining name (whose range is the definition site).
  | ActionPatternNotComparable (Expr Resolved) (Type' Resolved)
    -- ^ An argument slot of a regulative action pins a value of a __function__
    -- type — @MUST apply g@ under @GIVEN g IS A FUNCTION FROM NUMBER TO
    -- NUMBER@, or the same thing written @EXACTLY g@. Matching an event
    -- against a pinned value is an equality test, and two functions cannot be
    -- compared, so no event could ever match: the run dies with \"trying to
    -- check equality on types that do not support it\" at the first @#TRACE@.
    --
    -- Refused at check time rather than at the first trace (spec §4 R7): the
    -- reading cannot be what the drafter meant, and the two corrections — pin
    -- something comparable, or spell the placeholder as a name nothing else
    -- uses — are the same two R7 already offers for a reference that does not
    -- fit its slot.
    --
    -- Arguments: the pinned expression, as checked, and its type. A bare name
    -- is shown with where it is defined, and a function with type variables
    -- at its declared type, so that those read as written and not as inference
    -- variables.
  | ActionPatternNotComparableHolds (Expr Resolved) (Type' Resolved)
    -- ^ The same refusal, for a pinned value whose type is not a function type
    -- but holds one among the arguments of a type application: a @LIST OF@
    -- functions. Comparing two lists compares their elements, and no function
    -- can be compared. The field types of a record are not read.
    --
    -- Arguments: the pinned expression, as checked, and its type.
  | ActionPatternNotComparableSlot (Expr Resolved) (Type' Resolved)
    -- ^ The same refusal, for a pinned value whose slot holds a function, or a
    -- type that holds one, where the value's own type is not known to be
    -- either: a name defined lower in the file than the rule is a lambda with no
    -- signature, and its type is an unsolved variable when the action is
    -- checked. Whatever fits the slot is or holds a function, and no function
    -- can be compared.
    --
    -- Arguments: the pinned expression, as checked, and the slot's type.
  | ActionPatternNotComparableNames Name [(Name, Type' Resolved)]
    -- ^ The same refusal for a name in an argument slot whose every meaning
    -- is a function, once field selectors are left out (a field of any record
    -- is a placeholder there), where more than one function has the name:
    -- @MUST pay max@ with the prelude's two @max@. The checker could not pick
    -- one of them, and need not: no function can be compared, so the answer is
    -- the same for each.
    --
    -- Arguments: the name as written, and each function that has it, by its
    -- defining name and its type. One function is 'ActionPatternNotComparable'.
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | Why a clause of a multi-clause group is never tried.
--
-- Unstable also has @CoveredByClausesAbove@ (every input the clause matches
-- is matched by a clause above it), found from the redundant rows of its
-- coverage analysis. Main's analysis ('L4.TypeCheck.uncoveredRows') does not
-- compute redundant rows, so that form is not reported here; see
-- 'L4.TypeCheck.warnUnreachableClauses'.
data UnreachableClause
  = AfterClauseMatchingAnything Int
    -- ^ a clause above it matches every input; carries how many further
    -- clauses after this one are unreachable for the same reason
  | AfterClauseBindingNewName [Name] Int
    -- ^ a clause above it matches every input because its patterns are
    -- new names (the first argument, as written), such as a misspelled
    -- value; carries how many further clauses are unreachable for the same
    -- reason
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

data CheckWarning
  = PatternMatchRedundant [Branch Resolved]
  | PatternMatchesMissing (Maybe Int) [BranchLhs Resolved]
    -- ^ The branches, and where their list stops, if there are more
    -- ('L4.Limits.maxMissingBranches').
  | PatternClausesMissing SrcRange Name Int [[Pattern Resolved]]
    -- ^ A multi-clause DECIDE\/MEANS pattern-matching group does not cover
    -- all cases ('L4.TypeCheck.checkClauseMatrix'). Carries the hull of the
    -- clause-head ranges (the warning anchor — never @\<no location\>@), the
    -- group's head name for display, how many clauses it has, and one row per
    -- missing clause: one pattern per argument column, wildcard columns
    -- pre-substituted with the column's GIVEN name so the renderer is dumb.
  | PatternClauseUnreachable SrcRange Name UnreachableClause
    -- ^ A clause of a multi-clause DECIDE\/MEANS group can never be tried
    -- ('L4.TypeCheck.warnUnreachableClauses'). Carries the clause head's
    -- range, the group's head name for display, and why.
  | ClauseAnnotationUnused SrcRange Name Int Text Bool
    -- ^ An @\@desc@, @\@export@ or @\@nlg@ written between two clauses of a
    -- multi-clause group, which takes its annotations from above its first
    -- clause only ('L4.TypeCheck.checkClauseMatrix'). Carries the
    -- annotation's range, the group's head name, the later clause's number
    -- (counting from 1), the annotation as written (@\@export@, say), and
    -- whether the group has a GIVEN, which is where its @\@desc@ and
    -- @\@export@ go.
  | ClauseArityChanged SrcRange Name Int [Name]
    -- ^ A definition with no GIVEN of its own, right after a multi-clause
    -- group of the same name, that has another number of inputs than the
    -- group has patterns ('L4.TypeCheck.warnClauseArityChange'). It is not a
    -- clause of the group: it is a rule of its own, and the names after its
    -- head are its inputs. Carries the head's range, the name, the number of
    -- patterns each clause above has, and the definition's input names.
  | DeprecatedExactly DeprecatedExactlyInfo
    -- ^ An @EXACTLY@ written in a regulative action pattern. Since R1 of
    -- @specs\/todo\/PATTERN-REFERENCE-RULE-SPEC.md@ a bare name there already
    -- refers to what it names and a parenthesised expression already reads as
    -- an expression, so the keyword is redundant. Deprecated, not removed: it
    -- still parses and still means exactly what it meant.
    --
    -- Only fires inside a deontic action. R6 was decided DEONTIC-ONLY, so
    -- @EXACTLY@ remains the /only/ way to pin a value in a
    -- @CONSIDER … WHEN@ and is not deprecated there.
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | Everything 'DeprecatedExactly' needs to phrase its advice.
data DeprecatedExactlyInfo = MkDeprecatedExactlyInfo
  { range :: Maybe SrcRange
    -- ^ The range of the @EXACTLY@ keyword itself — the warning's anchor, so
    -- the squiggle sits under the word being retired rather than under the
    -- whole pattern.
  , advice :: ExactlyAdvice
    -- ^ Whether the keyword can be dropped here, and what to write if it can.
  }
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | What the 'DeprecatedExactly' warning can honestly advise, which depends on
-- how R1 would read the operand once the keyword is gone.
--
-- R3 as first drafted claimed the drop was always meaning-preserving, on the
-- reasoning that an operand resolving to nothing is already an error today. It
-- is — but that error is \"could not find a definition\", and under R1 the
-- bare name becomes a silently-matching placeholder instead, which is the very
-- defect (smucclaw\/l4-ide#955) the rule exists to remove. So the advice is
-- conditional, and there are __two__ ways for it to be withheld, not one.
data ExactlyAdvice
  = DropTheKeyword Text
    -- ^ The pasteable text that replaces @EXACTLY \<operand\>@: the bare name
    -- for a name operand, the parenthesised expression otherwise. Safe: a
    -- literal is already a literal in pattern position, a constructor is
    -- already a constructor pattern, and a reference is what @EXACTLY@ meant.
  | KeepItUnresolved
    -- ^ A bare-name operand that names nothing in scope, or only a field
    -- selector: R1 would read it as a fresh placeholder matching anything.
  | KeepItShadowedByConstructor Name
    -- ^ A bare-name operand that names __both__ a data constructor and a
    -- value. @EXACTLY n@ evaluates @n@ as an expression, which is the value;
    -- the bare name takes R1's first row, which is the constructor. Both
    -- readings type-check and they mean different things, so the drop would
    -- silently change the rule. Carries the operand as written.
  | KeepItBracketReadAsPattern Name
    -- ^ A bracketed operand in which a name that is not read as a reference
    -- stands where the bracket, without the keyword, is read as a pattern for
    -- it: a constructor with a word of a rule after it, a name that is a
    -- constructor and a value, or a name that names nothing in scope, as the
    -- first name of the bracket or as an argument of a
    -- constructor that starts it. With the keyword the bracket is an
    -- expression. Without it, the pattern parser can read the bracket as a
    -- pattern, which is refused or means something else. Carries the name as
    -- written.
  | KeepItField Name
    -- ^ As 'KeepItBracketReadAsPattern', where the name is a field selector, as
    -- in @EXACTLY (total order)@. The genitive, @(order's total)@, is read as an
    -- expression without the keyword. Carries the field as written.
  | KeepItFollowedByInCall Name
    -- ^ A bracketed operand that starts with a name that refers to something
    -- and has an argument that holds a @FOLLOWED BY@, whether the name is
    -- applied to the argument or starts a call of a rule with words of its own
    -- that has it for an argument. With the keyword the bracket is an
    -- expression. Without it, the pattern parser reads the bracket as a
    -- pattern, and a pattern that applies a name to a @FOLLOWED BY@ has no
    -- reading as an expression, so the name is refused as a constructor that is
    -- not there. Carries the first name as written.
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | When rewriting the 'Anno' of a syntax node, we encountered an internal error.
-- We expected a certain number of 'AnnoHole's, e.g., in a binary operation we expect 2 'AnnoHole's,
-- but we got a different number.
--
-- This is an internal error that shouldn't occur.
data HoleInfo = HoleInfo
  { expected :: !Int
  , got :: !Int
  }
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

data InternalCheckError =
    MissingSrcRangeForDeclaration Anno
  | MissingDeclForSrcRange Anno
  deriving stock Show
  deriving anyclass Exception

data ExpectationContext =
    ExpectAssumeSignatureContext (Maybe SrcRange) -- actual result range from the signature, if it exists
  -- | ExpectProjectionSelectorContext
  | ExpectIfConditionContext -- condition of if-then-else
  | ExpectPatternScrutineeContext (Expr Resolved) -- pattern type must match type of scrutinee
  | ExpectClauseInputContext RawName Int Bool
    -- ^ a clause pattern of a multi-clause group must match the type of the
    -- input it stands in for: the group's name, the input's 1-based
    -- position, and whether the GIVEN declares its type. See
    -- 'L4.TypeCheck.checkConsider'.
  | ExpectOperatorArgContext Text (Maybe Int)
    -- ^ an operand of an operator: the operator as written in the source
    -- ('L4.TypeCheck.operatorAsWritten'), and the operand's 1-based position
    -- ('Nothing' for the only operand of a prefix operator such as NOT)
  | ExpectPercentArgumentContext -- arg of '%'
  | ExpectConsArgument2Context -- second arg of cons
  | ExpectIfBranchesContext -- all branches of an if-then-else must have the same type
  | ExpectConsiderBranchesContext -- all branches of a consider must have the same type
  | ExpectHomogeneousListContext -- all elements of a list literal must have the same type
  | ExpectNamedArgContext Resolved Resolved -- function, name of arg
  | ExpectAppArgContext Bool Resolved Int -- projection?, function, number of arg
  | ExpectBinOpArgContext Text Int -- opname, number of arg (TODO: it would be better to have the token and its range here!)
  | ExpectDecideSignatureContext (Maybe SrcRange) -- actual result type range from the signature, if it exists
  | ExpectRegulativePartyContext -- party clause of obligation
  | ExpectRegulativeActionContext -- action clause of obligation
  | ExpectActionPatternReferenceContext Name
    -- ^ R7: a bare name in a regulative action pattern that R1 read as a
    -- REFERENCE, being checked against the slot it fills. It gets its own
    -- context because its type mismatch is the one diagnostic the R1
    -- principle deliberately does not correct: the checker cannot tell a
    -- wrongly-typed reference from a wildcard that wants a different
    -- spelling, so the message names BOTH corrections. Carries the name as
    -- written.
  | ExpectRegulativeDeadlineContext -- within clause of obligation
  | ExpectRegulativeTimestampContext -- timestamp of a regulative event
  | ExpectRegulativeFollowupContext -- hence clause of regulative rule
  | ExpectRegulativeContractContext -- when invoking a contract directive
  | ExpectRegulativeEventContext -- check an event expr
  | ExpectRegulativeProvidedContext -- the provided clauses are predicates on the variables bound by the pattern
  | ExpectAssertContext -- assertions should be Boolean
  | ExpectPostUrlContext -- URL argument of POST
  | ExpectPostHeadersContext -- headers argument of POST
  | ExpectPostBodyContext -- body argument of POST
  | ExpectConcatArgumentContext -- argument of CONCAT
  | ExpectAsStringArgumentContext -- argument of AS STRING
  | ExpectBreachReasonContext -- reason argument of BREACH
  | ExpectRefuseMessageContext -- message argument of REFUSE
  | ExpectAssertRefusedBecauseContext -- the BECAUSE literal of #ASSERT REFUSED
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

data NonDistinctContext =
    NonDistinctConstructors
  | NonDistinctSelectors
  | NonDistinctQuantifiers
  | NonDistinctTypeAppForm
  | NonDistinctTermAppForm
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

data CheckErrorContext =
    WhileCheckingDeclare Name CheckErrorContext
  | WhileCheckingDecide Name CheckErrorContext
  | WhileCheckingAssume Name CheckErrorContext
  | WhileCheckingExpression (Expr Name) CheckErrorContext
  | WhileCheckingPattern (Pattern Name) CheckErrorContext
  | WhileCheckingType (Type' Name) CheckErrorContext
  | None
  deriving stock (Eq, Generic, Show)
  deriving anyclass (NFData)

data Severity = SWarn | SError | SInfo
  deriving stock (Eq, Show)

-- | THE canonical severity mapping for checker diagnostics — the one place
-- that decides what blocks ('SError'), what warns ('SWarn'), and what is
-- informational only ('SInfo'). Candidate viability during type-directed
-- disambiguation ('viableCandidate', used by 'prune'\/'orElse'\/'softprune')
-- and the diagnostic renderers all key off this single definition.
severity :: CheckErrorWithContext -> Severity
severity (MkCheckErrorWithContext e _) =
  case e of
    CheckInfo {}              -> SInfo
    CheckWarning {}           -> SWarn
    ActionPatternReference {} -> SInfo
    _                         -> SError

-- | The stable diagnostic code of a checker diagnostic.
--
-- A code is what tools match on instead of a message, so codes are API:
--
--   * A code is a descriptive slug, @area/what-happened@, not a number.
--   * A code is never renamed casually and never reused for something else,
--     even after its diagnostic is gone. Rewording a message does not change
--     its code.
--   * A code never contains anything the user wrote.
--   * Add a new code to @jl4-lsp/DIAGNOSTIC-CODES.md@ when you add it here.
--
-- The area says what kind of finding it is, not which stage reported it, so a
-- checker warning about code that is probably wrong is a @lint/@ code. Parse
-- errors, evaluation results and annotation warnings have the same promise:
-- 'L4.Lexer.parseErrorCode', 'L4.EvaluateLazy.evalDirectiveCode' and
-- 'L4.Parser.AnnotationWarning.annotationWarningCode'.
--
-- This match has no wildcard on purpose, so that a new constructor stops the
-- build here until it has a code.
checkErrorCode :: CheckError -> Text
checkErrorCode = \ case
  OutOfScopeError {}             -> "check/unknown-identifier"
  KindError {}                   -> "check/wrong-type-argument-count"
  TypeMismatch {}                -> "check/type-mismatch"
  InconsistentNameInSignature {} -> "check/name-not-in-definition"
  InconsistentNameInAppForm {}   -> "check/name-not-in-signature"
  ClausePatternCountMismatch {}  -> "check/clause-pattern-count"
  ExportedClausesWithoutGiven {} -> "check/export-clauses-without-given"
  DefinitionInMixfixForm {}      -> "check/definition-in-mixfix-form"
  ClauseInMixfixForm {}          -> "check/clause-in-mixfix-form"
  NonDistinctError {}            -> "check/duplicate-name"
  AmbiguousTermError {}          -> "check/ambiguous-identifier"
  AmbiguousOperatorError {}      -> "check/ambiguous-operator"
  AmbiguousTypeError {}          -> "check/ambiguous-type"
  InternalAmbiguityError         -> "check/internal-error"
  IncorrectArgsNumberApp {}      -> "check/wrong-argument-count"
  IllegalApp {}                  -> "check/not-a-function"
  IllegalAppNamed {}             -> "check/not-a-function"
  IncompleteAppNamed {}          -> "check/missing-named-arguments"
  CheckInfo {}                   -> "check/result"
  CheckWarning w                 -> checkWarningCode w
  IllegalTypeInKindSignature {}  -> "check/invalid-type-parameter"
  MissingEntityInfo {}           -> "check/internal-error"
  DesugarAnnoRewritingError {}   -> "check/internal-error"
  AmbiguousPhrase {}             -> "check/ambiguous-phrase"
  UnreadablePhrase {}            -> "check/unreadable-phrase"
  CyclicComputedFields {}        -> "check/cyclic-computed-fields"
  CyclicTypeSynonyms {}          -> "check/cyclic-type-synonyms"
  SynonymExpansionLimit {}       -> "check/type-synonym-chain-too-long"
  SuppliedComputedField {}       -> "check/supplied-computed-field"
  NotReachesConnective {}        -> "check/negation-reaches-over-connective"
  ActionPatternReference {}      -> "lint/action-pattern-reference"
  ActionPatternNotComparable {}  -> "check/action-pattern-not-comparable"
  ActionPatternNotComparableNames {} -> "check/action-pattern-not-comparable"
  ActionPatternNotComparableSlot {} -> "check/action-pattern-not-comparable"
  ActionPatternNotComparableHolds {} -> "check/action-pattern-not-comparable"

-- | The code of a checker warning. See 'checkErrorCode'.
checkWarningCode :: CheckWarning -> Text
checkWarningCode = \ case
  PatternMatchRedundant {}    -> "lint/redundant-branch"
  PatternMatchesMissing {}    -> "lint/non-exhaustive-match"
  PatternClausesMissing {}    -> "lint/non-exhaustive-clauses"
  PatternClauseUnreachable {} -> "lint/unreachable-clause"
  ClauseAnnotationUnused {}   -> "lint/misplaced-clause-annotation"
  ClauseArityChanged {}       -> "lint/clause-arity-changed"
  DeprecatedExactly {}        -> "lint/deprecated-exactly"

-- | Is this candidate still viable? Only 'SError'-severity diagnostics fail
-- a candidate. A warning attached along the way must NOT influence name
-- resolution: with a purely structural test (any diagnostic = failure), a
-- mere exhaustiveness warning inside one branch of a type-directed
-- disambiguation knocks out the correct candidate, and resolution collapses
-- into a spurious "multiple definitions" error.
--
-- The walk stops at the first fatal diagnostic, so rejected candidates cost
-- no more than under the old structural test whenever their first
-- diagnostic is already fatal (the common case).
viableCandidate :: With CheckErrorWithContext a -> Bool
viableCandidate = \ case
  Plain _  -> True
  With e w -> severity e /= SError && viableCandidate w

-- | How many viable outcomes of the search an outcome stands for: none if it
-- is not viable, two if it is plural ('CheckState.plural'), else one. Every
-- place that decides by how many viable outcomes there are (none, one, or
-- several) counts with this.
outcomeWeight :: (With CheckErrorWithContext a, CheckState) -> Int
outcomeWeight (w, st)
  | not (viableCandidate w) = 0
  | st.plural               = 2
  | otherwise               = 1

-- | The outcomes with each plural viable one written as the two it stands
-- for, side by side: what a list of outcomes that were never merged would
-- read as, to code that was written for such a list.
expandPlural :: [(With CheckErrorWithContext a, CheckState)] -> [(With CheckErrorWithContext a, CheckState)]
expandPlural = concatMap (\ o -> if outcomeWeight o >= 2 then [o, o] else [o])

-- | The state a counting combinator ('prune', 'softprune',
-- 'forkWithLazyFallback') runs its computation from: the state it was
-- entered with, without 'CheckState.plural'. A combinator counts the viable
-- outcomes OF ITS OWN SEARCH. A flag it was entered with says that the path
-- around it stands for two, which the consumer that made the merge counts;
-- read here, it counted that path again, once per combinator on the way,
-- and a search with one viable outcome inside a plural path (a @WHERE@
-- constant's own 'prune', in an operand after a merged one) was read as an
-- ambiguity, which killed the path, and the module took the meaning that was
-- left.
fromEntry :: CheckState -> CheckState
fromEntry s = s { plural = False }

-- | Put back on every outcome of a counting combinator the flag it was
-- entered with ('fromEntry'), neither doubled nor cleared: an outcome of a
-- path that stands for two still stands for two.
backToEntry :: CheckState -> [(With CheckErrorWithContext a, CheckState)] -> [(With CheckErrorWithContext a, CheckState)]
backToEntry s0
  | s0.plural = map (\ (w, st) -> (w, st { plural = True }))
  | otherwise = id

-- | The answers to @#CHECK@ directives among a module's diagnostics.
-- A @#CHECK@ is answered with a 'CheckInfo', the only 'SInfo' diagnostic.
-- The warnings beside it ('SWarn', such as a @CONSIDER@ that misses a case)
-- do not block a check either, but they answer no directive, so whatever lists
-- @#CHECK@ results, the editor's Inspector panel and its directive listing
-- among them, must leave them out.
checkDirectiveResults :: [CheckErrorWithContext] -> [CheckErrorWithContext]
checkDirectiveResults = filter isCheckResult
  where
    isCheckResult (MkCheckErrorWithContext CheckInfo {} _) = True
    isCheckResult _                                        = False

instance HasSrcRange CheckErrorWithContext where
  rangeOf (MkCheckErrorWithContext e ctx) = rangeOf e <|> rangeOf ctx

instance HasSrcRange CheckErrorContext where
  rangeOf None = Nothing
  rangeOf (WhileCheckingDeclare n _)    = rangeOf n
  rangeOf (WhileCheckingDecide n _)     = rangeOf n
  rangeOf (WhileCheckingAssume n _)     = rangeOf n
  rangeOf (WhileCheckingExpression e _) = rangeOf e
  rangeOf (WhileCheckingPattern p _)    = rangeOf p
  rangeOf (WhileCheckingType t _)       = rangeOf t

instance HasSrcRange CheckError where
  rangeOf (OutOfScopeError n _ _)           = rangeOf n
  rangeOf (InconsistentNameInSignature n _) = rangeOf n
  rangeOf (InconsistentNameInAppForm n _)   = rangeOf n
  rangeOf (ClausePatternCountMismatch r _ _ _) = r
  rangeOf (ExportedClausesWithoutGiven r _) = r
  rangeOf (DefinitionInMixfixForm r _ _) = r
  rangeOf (ClauseInMixfixForm r _) = r
  rangeOf (CheckInfo _ mr)                  = mr
  -- The clause-head hull anchors the warning; it wins over the enclosing
  -- WhileCheckingDecide context range via @rangeOf e <|> rangeOf ctx@ above.
  rangeOf (CheckWarning (PatternClausesMissing r _ _ _)) = Just r
  rangeOf (CheckWarning (PatternClauseUnreachable r _ _)) = Just r
  rangeOf (CheckWarning (ClauseAnnotationUnused r _ _ _ _)) = Just r
  rangeOf (CheckWarning (ClauseArityChanged r _ _ _)) = Just r
  rangeOf (CheckWarning (DeprecatedExactly info)) = info.range
  rangeOf (NotReachesConnective site)       = Just site.range
  rangeOf (ActionPatternReference n _)      = rangeOf n
  rangeOf (ActionPatternNotComparable e _)  = rangeOf e
  rangeOf (ActionPatternNotComparableNames n _) = rangeOf n
  rangeOf (ActionPatternNotComparableSlot e _) = rangeOf e
  rangeOf (ActionPatternNotComparableHolds e _) = rangeOf e
  rangeOf _                                 = Nothing

-- | A checked function signature.
data FunTypeSig = MkFunTypeSig
  { anno :: Anno
  , rtysig :: TypeSig Resolved
  -- ^ Already checked 'TypeSig'
  , rappForm :: AppForm Resolved
  -- ^ Already checked 'AppForm'
  , resultType :: Type' Resolved
  -- ^ Result type of the function
  , name :: CheckInfo
  -- ^ Name of this function
  , arguments :: [CheckInfo]
  -- ^ Arguments to the function.
  -- Includes type variables.
  , mixfixInfo :: Maybe MixfixInfo
  -- ^ If this is a mixfix function, its pattern info. Nothing for prefix functions.
  }
  deriving (Show, Eq, Generic)
  deriving anyclass (SOP.Generic, NFData)

-- | A checked declaration signature.
--
-- Contains in particular kind info for the type-level declaration.
--
data DeclTypeSig = MkDeclTypeSig
  { anno :: Anno
  , rtysig :: TypeSig Resolved
  -- ^ Already checked 'TypeSig'
  , rappForm :: AppForm Resolved
  -- ^ Already checked 'AppForm'
  , typeSynonym :: Maybe (Type' Name)
  -- ^ Whether this 'DeclaredHeadCache' is a type synonym.
  -- If yes, what is its *unchecked* type?
  , name :: CheckInfo
  -- ^ Name of this data type.
  , tyVars :: [CheckInfo]
  -- ^ Type variable arguments of this data type.
  }
  deriving (Show, Eq, Generic)
  deriving anyclass (SOP.Generic, NFData)

data DeclChecked a = MkDeclChecked
  { payload :: a
  , publicNames :: [CheckInfo]
  }
  deriving stock (Eq, Functor, Generic, Show)
  deriving anyclass (SOP.Generic, NFData)

type DeclareOrAssume = Either (Declare Resolved) (Assume Resolved)

-- | Registry of mixfix functions, indexed by their canonical name.
-- The canonical name encodes the full mixfix pattern with @_@ for parameter slots,
-- e.g. @"tax on _ item costing _ as GST in _"@.
-- This enables unambiguous lookup even when multiple functions share the same first keyword.
--
-- The registry also maintains a secondary index from first keyword to canonical names,
-- and a set of all keywords, for efficient call-site resolution.
data MixfixRegistry = MkMixfixRegistry
  { byCanonicalName :: !(Map RawName [FunTypeSig])
    -- ^ Primary index: canonical name -> function signatures
  , byFirstKeyword  :: !(Map RawName [RawName])
    -- ^ Secondary index: first keyword -> list of canonical names
  , keywordUniverse :: !(Set RawName)
    -- ^ All keywords appearing in any registered mixfix function
  }
  deriving (Show, Eq, Generic)
  deriving anyclass (NFData)

emptyMixfixRegistry :: MixfixRegistry
emptyMixfixRegistry = MkMixfixRegistry Map.empty Map.empty Set.empty

-- | Merge two registries (used when combining scopes).
--
-- Entries are merged with 'List.union', which keeps the first copy of an entry
-- and drops later copies equal to it. A module's registry already holds every
-- entry of its imports' registries, so merging with @++@ kept one copy per
-- import PATH: with n modules that each import every earlier one, the last
-- held 2^(n-1) copies of the first module's one mixfix function, all
-- deep-forced with the rest of its 'TypeCheckResult', and
-- 'lookupByFirstKeyword' returned the product of two such lists
-- (smucclaw\/l4-ide#1008). A 'FunTypeSig' holds its name's 'Unique', which
-- embeds the defining module, so two definitions are never equal and only a
-- copy of the same definition is dropped; 'byFirstKeyword' lists canonical
-- names, which 'lookupByFirstKeyword' resolves through 'byCanonicalName'.
-- That changes no reader:
-- 'L4.TypeCheck.tryMatchAnyPattern' (which keeps the first error),
-- 'L4.TypeCheck.tryMatchFlattenedPattern' and
-- 'L4.TypeCheck.tryMatchParamPositions' stop at the first candidate that
-- matches, a copy of an earlier candidate would have matched or failed as that
-- one did, the rest test for any candidate, and
-- 'L4.Export.Document.mixfixHeadingsFromRegistry' builds a 'Map.fromList'
-- keyed by 'Unique'.
unionMixfixRegistry :: MixfixRegistry -> MixfixRegistry -> MixfixRegistry
unionMixfixRegistry r1 r2 = MkMixfixRegistry
  { byCanonicalName = Map.unionWith List.union r1.byCanonicalName r2.byCanonicalName
  , byFirstKeyword  = Map.unionWith List.union r1.byFirstKeyword r2.byFirstKeyword
  , keywordUniverse = Set.union r1.keywordUniverse r2.keywordUniverse
  }

-- | Check if a given raw name is a known mixfix keyword in this registry.
isRegisteredKeyword :: RawName -> MixfixRegistry -> Bool
isRegisteredKeyword kw reg = kw `Set.member` reg.keywordUniverse

-- | Look up candidate function signatures by first keyword.
-- Returns all signatures whose mixfix pattern starts with the given keyword.
lookupByFirstKeyword :: RawName -> MixfixRegistry -> [FunTypeSig]
lookupByFirstKeyword kw reg =
  case Map.lookup kw reg.byFirstKeyword of
    Nothing -> []
    Just canonNames -> concatMap (\cn -> fromMaybe [] $ Map.lookup cn reg.byCanonicalName) canonNames

-- | Look up function signatures by canonical name (direct, unambiguous lookup).
lookupByCanonicalName :: RawName -> MixfixRegistry -> [FunTypeSig]
lookupByCanonicalName cn reg = fromMaybe [] $ Map.lookup cn reg.byCanonicalName

data CheckEnv =
  MkCheckEnv
    { moduleUri            :: !NormalizedUri
    , limits               :: !Limits
    -- ^ Where the checker stops listing what is missing.
    , environment          :: !Environment
    , entityInfo           :: !EntityInfo
    , functionTypeSigs     :: !(Map SrcRange FunTypeSig)
    , declTypeSigs         :: !(Map SrcRange DeclTypeSig)
    , declareDeclarations  :: !(Map SrcRange (DeclChecked (Declare Resolved)))
    , assumeDeclarations   :: !(Map SrcRange (DeclChecked (Assume Resolved)))
    , mixfixRegistry       :: !MixfixRegistry
    -- ^ Registry of mixfix functions indexed by their first keyword
    , sectionImports       :: !(Map NormalizedUri SectionImport)
    -- ^ The modules imported under a § heading, by file. Their names are in
    -- scope in a section that imports them, and in the sections under it
    -- ('L4.TypeCheck.withSectionImports'), not in the rest of the file. A
    -- module imported at the top of the file is in 'environment' and
    -- 'mixfixRegistry' from the start.
    , membersOutOfScope    :: Map RawName [Unique]
    -- ^ The fields and constructors, by name, that belong to a type the file
    -- can reach but whose names are not in scope: those of a module imported
    -- under a heading, here or in an imported file, and those that give way to
    -- a section's own import. A value of such a type can be used where its
    -- type's names are not in scope, and then @'s@ and a pattern read a field
    -- or a constructor by the value's type ('L4.TypeCheck.memberByType').
    -- Lazy: only a projection or a pattern asks for it.
    , computedFields       :: !(Map RawName (Set RawName))
    -- ^ Map from record type RawName to set of computed field RawNames.
    -- Used to produce better error messages when a user tries to supply
    -- a computed field in a record constructor.
    , errorContext         :: !CheckErrorContext
    , sectionStack         :: ![NonEmpty Text]
    , localBindings        :: !(Set Unique)
    -- ^ Uniques of the lexical LOCAL bindings currently in scope: function
    -- parameters, WHERE\/LET bindings, pattern variables, and type variables.
    -- These are introduced during body inference (via 'extendKnownMany') as
    -- opposed to module-level bindings and imported ones (introduced via
    -- 'extendKnownGlobalMany', or by 'unionImportedCheckEnv'). 'TermKind'
    -- cannot tell the two apart: a WHERE local and a top-level @MEANS@ are
    -- both 'Computable'. Name resolution does not read this set; the one
    -- reader is 'L4.TypeCheck.actionNameReading'.
    , actionPatternPos     :: !ActionPatternPos
    -- ^ Where in a /regulative action pattern/ the checker currently is, if
    -- anywhere. This is the flag that switches on R1 of
    -- @specs\/todo\/PATTERN-REFERENCE-RULE-SPEC.md@: a bare name inside a
    -- deontic action refers to what it names, while the very same production
    -- inside a @CONSIDER … WHEN@ still binds a fresh name (R6 was decided
    -- DEONTIC-ONLY). Nothing in the pattern itself distinguishes the two
    -- sites, so the distinction has to be carried down from the caller.
    --
    -- Set by 'L4.TypeCheck.checkActionPattern' and stepped inward by
    -- 'L4.TypeCheck.descendActionPattern'; cleared by
    -- 'L4.TypeCheck.leaveActionPattern' whenever the checker descends from a
    -- pattern into an /expression/, because an expression may contain a
    -- @CONSIDER@ of its own whose branch patterns are not action patterns.
    , unlessOperand        :: !(Maybe SrcRange)
    -- ^ The source range of @r@ while @l UNLESS r@ is checked. The checker
    -- reads it as @l AND (NOT r)@ ('L4.Parser.infixUnless'), so that a type
    -- error in @r@ names UNLESS rather than a NOT the author never wrote.
    , scopeDepth           :: !Int
    -- ^ How deep in local scopes the checker is: 0 among the module's own
    -- and imported definitions, and one more for each scope opened inside a
    -- body ('extendEnv'). A phrase reads a name as a word of a mixfix rule
    -- unless a binding deeper than the rule shadows it ('bindingDepths').
    , bindingDepths        :: !(Map Unique Int)
    -- ^ The 'scopeDepth' each local binding was made at. A binding not here
    -- is a definition of the module or of an import: depth 0.
    }
  deriving stock (Eq, Generic, Show)
  deriving anyclass (NFData)

-- | Where the checker is with respect to a regulative action pattern.
-- See 'CheckEnv.actionPatternPos'.
data ActionPatternPos
  = NotInActionPattern
    -- ^ An ordinary pattern: a @CONSIDER … WHEN@ branch, or a multi-clause
    -- @DECIDE@ head. A bare name binds (the pre-existing behaviour).
  | AtActionHead
    -- ^ The outermost pattern of a @MUST@\/@MAY@\/@SHANT@\/@DO@ action. R1
    -- applies, but the R5 notice does not: a bare action name denoting a
    -- module-level action IS the idiom here, and the head has a declared
    -- expected type to catch an accidental capture.
  | InActionArgument
    -- ^ An argument slot inside an action pattern, at any depth. R1 applies
    -- and so does the R5 notice: this is the position that had no net.
  deriving stock (Eq, Generic, Show)
  deriving anyclass (NFData)

-- | What an IMPORT under a § heading brings into scope there: the names and
-- the mixfix forms of the module it names ('sectionImports').
data SectionImport =
  MkSectionImport
    { importedEnvironment    :: !Environment
    , importedMixfixRegistry :: !MixfixRegistry
    , importedUnder          :: !ImportedUnder
    }
  deriving stock (Eq, Generic, Show)
  deriving anyclass (NFData)

-- | A module that is imported under § headings: its name as the IMPORT writes
-- it, and the headings, in the order of the file. A heading with no name is
-- left out.
data ImportedUnder =
  MkImportedUnder
    { importedModule :: !Name
    , headings       :: ![Name]
    }
  deriving stock (Eq, Generic, Show)
  deriving anyclass (NFData)

-- | Merge a dependency of a module into its 'CheckEnv', by where the module
-- imports it. Both places that check a module against its imports
-- (@L4.Import.Resolution@ and @LSP.L4.Rules@) go through this.
--
-- - Imported at the top of the file: its names are in scope in all of it
--   ('unionImportedCheckEnv').
-- - Imported under a heading: its names are kept aside for the sections that
--   import it ('sectionImports'). A module imported in both places is in both,
--   so that its names have priority in the section that repeats the import.
-- - Neither, a module only an import imports: its names come with that import,
--   where they are in scope at all.
--
-- In each case its entities are merged. A rule of the section that imports a
-- module can be called from anywhere, so a value of one of the module's types
-- can turn up anywhere.
--
-- The importer's IMPORTs must have been given their files ('updateImport').
unionDependencyCheckEnv :: Module Name -> NormalizedUri -> CheckEnv -> Environment -> EntityInfo -> MixfixRegistry -> CheckEnv
unionDependencyCheckEnv importer = \ depUri accEnv depEnvironment depEntityInfo depMixfixRegistry ->
  let
    atTop :: CheckEnv
    atTop
      | depUri `Set.member` topUris = unionImportedCheckEnv accEnv depEnvironment depEntityInfo depMixfixRegistry
      | otherwise = over #entityInfo (`Map.union` depEntityInfo) accEnv

    underHeading :: ImportedUnder -> CheckEnv
    underHeading under =
      over #sectionImports (Map.insert depUri (MkSectionImport depEnvironment depMixfixRegistry under)) atTop
  in
    maybe atTop underHeading (Map.lookup depUri underHeadings)
  where
    topUris = Set.fromList (topImportUris importer)

    underHeadings = Map.fromListWith (\ later earlier -> earlier { headings = earlier.headings <> later.headings })
      [ (u, MkImportedUnder n (maybeToList heading))
      | (heading, MkImport _ n (Just u)) <- sectionImportDecls importer
      ]

-- | Extend a module's accumulated 'CheckEnv' with the public surface of one
-- imported (already type-checked) module. This is THE import-boundary merge:
-- both the batch import resolution (@L4.Import.Resolution@) and the LSP
-- build rule (@LSP.L4.Rules@) go through it, so their semantics cannot
-- drift apart again. (They once did: one site silently left-biased
-- conflicting 'entityInfo' entries, the other @assert@ed equality — an
-- assert GHC compiles out at @-O@, so the two sites merely LOOKED
-- different. The by-equality variant also paid a deep structural 'Eq' per
-- colliding key, and collisions are the norm: every dependency's
-- 'entityInfo' embeds the builtins and its own transitive imports.)
--
-- Colliding 'entityInfo' keys are unioned left-biased. This is safe
-- because a 'Unique' embeds its defining module and each module is
-- type-checked once per session, so a key arriving via two import paths
-- (builtins, diamond dependencies) always carries identical copies of the
-- same entry.
--
-- Precondition: the imported 'EntityInfo' has already been zonked (had its
-- module's final substitution applied), so no inference variables leak
-- across the boundary.
--
-- The by-'SrcRange' frame-local maps ('functionTypeSigs', 'declTypeSigs',
-- 'declareDeclarations', 'assumeDeclarations') are deliberately reset:
-- their readers only ever look up syntax nodes of the module currently
-- being checked. 'computedFields' is reset too because it is keyed by
-- 'RawName' and unioning it across modules could conflate same-named
-- record types; the cost is error-message quality only (see the notes in
-- specs/as-built/checkenv-import-merge.md).
unionImportedCheckEnv :: CheckEnv -> Environment -> EntityInfo -> MixfixRegistry -> CheckEnv
unionImportedCheckEnv accEnv depEnvironment depEntityInfo depMixfixRegistry =
  MkCheckEnv
    { moduleUri = accEnv.moduleUri
    , limits = accEnv.limits
    , environment = Map.unionWith List.union accEnv.environment depEnvironment
    , entityInfo = Map.union accEnv.entityInfo depEntityInfo
    , functionTypeSigs = Map.empty
    , declTypeSigs = Map.empty
    , declareDeclarations = Map.empty
    , assumeDeclarations = Map.empty
    , mixfixRegistry = unionMixfixRegistry accEnv.mixfixRegistry depMixfixRegistry
    , sectionImports = accEnv.sectionImports
    , membersOutOfScope = Map.empty
    , computedFields = Map.empty
    , errorContext = None
    , sectionStack = []
    , localBindings = Set.empty
    , actionPatternPos = NotInActionPattern
    , unlessOperand = Nothing
    , scopeDepth = 0
    , bindingDepths = Map.empty
    }

newtype SectionNames =
  MkSectionNames
    { sectionNames :: [Text]
    }
  deriving stock (Eq, Generic, Show)
  deriving anyclass (NFData)

data CheckInfo = MkCheckInfo
  { names :: [Resolved]
  , checkEntity :: CheckEntity
  }
  deriving stock (Eq, Generic, Show)
  deriving anyclass (NFData)

newtype Check a =
  MkCheck (CheckEnv -> CheckState -> [(With CheckErrorWithContext a, CheckState)])

runCheck :: Check a -> CheckEnv -> CheckState -> [(With CheckErrorWithContext a, CheckState)]
runCheck (MkCheck f) = f

runCheck' :: CheckEnv -> CheckState -> Check a -> [(With CheckErrorWithContext a, CheckState)]
runCheck' e s (MkCheck f) = f e s


-- NOTES on the Check monad:
--
-- Contrary to my first belief, we cannot
-- afford making the complete CheckState global, because the substitution
-- must be branch-dependent. Unification can create bindings for a
-- previously introduced unification variable (prior to branches) that
-- become invalid if the branch is not selected. So we have to backtrack
-- the current substitution.
--
-- I'm not sure if the environment and supply should be backtracked.
-- The supply would be better / safer to be global? Why? If we ever want
-- to accept / merge the results of several branches, then we'd have to
-- be careful that we don't get inconsistencies. On the other hand, we
-- probably only want to do this if unification variables introduced in
-- the different branches have been unambiguously resolved, so it should
-- probably be fine.

data CheckResult =
  MkCheckResult
    { program        :: !(Module  Resolved)
    , errors         :: ![CheckErrorWithContext]
    , substitution   :: !Substitution
    , environment    :: !Environment
    , entityInfo     :: !EntityInfo
    , infoMap        :: !InfoMap
    , nlgMap         :: !NlgMap
    , scopeMap       :: !ScopeMap
    , descMap        :: !DescMap
    , mixfixRegistry :: !MixfixRegistry
    -- ^ Registry of mixfix functions from this module (to be propagated to importers)
    }

-- -------------------
-- Instances for Check
-- -------------------

instance Functor Check where
  fmap = liftM

instance Applicative Check where
  pure x =
    MkCheck $ \_ s -> [(Plain x, s)]
  (<*>) = ap

instance Monad Check where
  (>>=) :: forall a b. Check a -> (a -> Check b) -> Check b
  m >>= f =
    MkCheck $ \e s ->
      let
        results = runCheck m e s
      in
        concatMap (\ (wea, s') -> distributeWith (fmap (runCheck' e s' . f) wea)) results

instance MonadState CheckState Check where
  get :: Check CheckState
  get = MkCheck $ \_ s -> [(Plain s, s)]

  put :: CheckState -> Check ()
  put s = MkCheck $ \_ _ -> [(Plain (), s)]

instance MonadReader CheckEnv Check where
  ask = MkCheck \e s -> [(Plain e, s)]
  local f c = MkCheck $ runCheck c . f

instance MonadWith CheckErrorWithContext Check where
  with :: CheckErrorWithContext -> Check ()
  with e = MkCheck $ \_ s -> [(With e (Plain ()), s)]

instance Alternative Check where
  empty :: Check a
  empty = MkCheck $ \_ _ -> []

  (<|>) :: Check a -> Check a -> Check a
  (<|>) m1 m2 = MkCheck $ \e s -> runCheck m1 e s ++ runCheck m2 e s

-- ----------------------------------------------------------------------------
-- Primitives for Uniques, Errors and similar.
-- ----------------------------------------------------------------------------

step :: Check Int
step = do
  current <- use #supply
  let next = current + 1
  assign #supply next
  pure current

newUnique :: Check Unique
newUnique = do
  i <- step
  u <- asks (.moduleUri)
  pure (MkUnique 'c' i u)

addError :: CheckError -> Check ()
addError e = do
  ctx <- asks (.errorContext)
  with (MkCheckErrorWithContext e ctx)

addWarning :: CheckWarning -> Check ()
addWarning = addError . CheckWarning

fatalInternalError :: InternalCheckError -> Check a
fatalInternalError e = throw e

choose :: [Check a] -> Check a
choose = asum

anyOf :: [a] -> Check a
anyOf = asum . fmap pure

-- ----------------------------------------------------------------------------
-- JL4 specific primitives
-- ----------------------------------------------------------------------------

fresh :: RawName -> Check (Type' Resolved)
fresh prefix = do
  i <- step
  pure (InfVar emptyAnno prefix i)

outOfScope :: Name -> Type' Resolved -> Check Resolved
outOfScope n t = do
  imports <- asks (.sectionImports)
  outOfScopeUnless n t $ listToMaybe
    [ i.importedUnder | i <- Map.elems imports, Map.member (rawName n) i.importedEnvironment ]

-- | 'outOfScope', given the import under a § heading that defines the name, if
-- there is one to point to.
outOfScopeUnless :: Name -> Type' Resolved -> Maybe ImportedUnder -> Check Resolved
outOfScopeUnless n t elsewhere = do
  addError (OutOfScopeError n t elsewhere)
  u <- newUnique
  pure (OutOfScope u n)

ambiguousTerm :: Name -> [(Resolved, Type' Resolved)] -> Check Resolved
ambiguousTerm n xs = do
  inScope <- asks (Map.findWithDefault [] (rawName n) . (.environment))
  imports <- asks (.sectionImports)
  addError $ AmbiguousTermError n xs $ listToMaybe
    [ i.importedUnder
    | i <- Map.elems imports
    , any (`notElem` inScope) (Map.findWithDefault [] (rawName n) i.importedEnvironment)
    ]
  u <- newUnique
  pure (OutOfScope u n)

ambiguousType :: Name -> [(Resolved, Kind)] -> Check Resolved
ambiguousType n xs = do
  addError (AmbiguousTypeError n xs)
  u <- newUnique
  pure (OutOfScope u n)

-- | Is this 'Resolved' the sentinel that 'outOfScope', 'ambiguousTerm' and
-- 'ambiguousType' mint to make progress after a name-resolution failure?
--
-- Such a sentinel is only ever created *after* the corresponding
-- 'OutOfScopeError' \/ 'AmbiguousTermError' \/ 'AmbiguousTypeError' has been
-- reported, and its 'Unique' is deliberately never registered in the
-- 'EntityInfo'. Anything we subsequently derive from it is therefore known
-- garbage, and diagnostics about that garbage are cascade, not news.
isOutOfScope :: Resolved -> Bool
isOutOfScope OutOfScope{} = True
isOutOfScope _            = False

-- | Every 'Resolved' occurring in head (type constructor \/ type variable)
-- position within a type, outermost first.
--
-- Deliberately hand-written rather than derived via @gplate@: we want exactly
-- the names the type is *built from*, not whatever 'Resolved's may additionally
-- be squirrelled away inside 'Anno' payloads.
typeHeads :: Type' Resolved -> [Resolved]
typeHeads (Type _)        = []
typeHeads (TyApp _ n ts)  = n : concatMap typeHeads ts
typeHeads (Fun _ onts t)  =
  concatMap (typeHeads . optionallyNamedTypeType) onts ++ typeHeads t
typeHeads (Forall _ _ t)  = typeHeads t
typeHeads (InfVar _ _ _)  = []

-- ----------------------------------------------------------------------------
-- Info Map
-- ----------------------------------------------------------------------------


addInfoForSrcRange :: SrcRange -> Info -> Check ()
addInfoForSrcRange srcRange i = do
  env <- asks $ view #environment
  ei <- asks $ view #entityInfo
  modifying' #scopeMap $
    IV.insert (IV.srcRangeToInterval srcRange) (env, ei)
  modifying' #infoMap $
    IV.insert (IV.srcRangeToInterval srcRange) i

addNlgForSrcRange :: SrcRange -> Nlg -> Check ()
addNlgForSrcRange srcRange i =
  modifying' #nlgMap $
    IV.insert (IV.srcRangeToInterval srcRange) i

addDescForSrcRange :: SrcRange -> Text -> Check ()
addDescForSrcRange srcRange t =
  modifying' #descMap $
    IV.insert (IV.srcRangeToInterval srcRange) t

-- ----------------------------------------------------------------------------
-- JL4 specific primitives for resolving names
-- ----------------------------------------------------------------------------

resolvedType :: Resolved -> Check Resolved
resolvedType n = do
  ei <- asks (.entityInfo)
  case Map.lookup (getUnique n) ei of
    Nothing -> do
      -- TODO: there are cases where this situation is a clear bug.
      -- Sometimes, it is fine, e.g. when the 'Resolved' is 'OutOfScope'.
      -- Tricky what to do here.
      -- addError $ MissingEntityInfo n
      pure n
    Just (_, checkEntity) ->
      case checkEntity of
        KnownType kind _resolved _ -> do
          setAnnResolvedKindOfResolved kind n
        KnownTerm ty term -> do
          setAnnResolvedTypeOfResolved ty (Just term) n
        KnownTypeVariable -> do
          setAnnResolvedAsTypeVar n
        KnownSection _ -> pure n -- TODO: this is probably not what we want, maybe some internal error?

lookupRawNameInEnvironment :: RawName -> Check [(Unique, Name, CheckEntity)]
lookupRawNameInEnvironment rn = do
  env <- asks (.environment)
  ei  <- asks (.entityInfo)
  let
      proc :: Unique -> Maybe (Unique, Name, CheckEntity)
      proc u = do
        (o, ce) <- Map.lookup u ei
        pure (u, o, ce)

      candidates :: [(Unique, Name, CheckEntity)]
      candidates = mapMaybe proc (Map.findWithDefault [] rn env)

  pure candidates

isTopLevelBindingInSection :: Unique -> Section Resolved -> Bool
isTopLevelBindingInSection u (MkSection _a  _mn _maka decls) = any (elem u . map getUnique . relevantResolveds) decls
  where
  relevantResolveds = \ case
    Declare _ (MkDeclare _ _ af _) -> appFormHeads af
    Decide _ (MkDecide _ _ af _) -> appFormHeads af
    Assume _ (MkAssume _ _ af _) -> appFormHeads af
    Directive _ _ -> []
    Import _ _ -> []
    Timezone _ _ -> []
    -- NOTE: Sections are a toplevel binding in the current section but can also contain further
    -- toplevel bindings
    Section _ (MkSection _ mr maka decls') -> toResolved mr <> toResolved maka <> foldMap relevantResolveds decls'

resolveTerm' :: (TermKind -> Bool) -> Name -> Check (Resolved, Type' Resolved)
resolveTerm' p n = resolveTermFiltered p (const True) n pure

-- | Continuation-passing overload resolution with a candidate pre-filter
-- (smucclaw\/l4-ide#929; ported from legalese\/l4-ide#169).
--
-- This is 'resolveTerm'' with two extra capabilities, both byte-neutral on
-- every program whose resolution behaviour they do not speed up:
--
--  1. A /viability/ predicate over each candidate's declared type. In the
--     multi-candidate arm, candidates the predicate rejects are dropped from
--     the type-directed 'choose' fork. Callers must only reject candidates
--     that are DEFINITELY incompatible with the call site (see
--     'appCandidateFilter' in "L4.TypeCheck"): sibling branches of '<|>'
--     start from the same entry state ('Alternative' above), so removing a
--     branch that can only fail cannot perturb any surviving branch's minted
--     uniques, bindings, or error chain. The 'ambiguousTerm' fallback is
--     still built from the UNFILTERED candidate list, so ambiguity
--     diagnostics enumerate every candidate exactly as before. The type is
--     passed as declared, not through 'applySubst' (whose path compression
--     writes the substitution); the predicate reads the substitution itself.
--
--  2. The rest of the caller's computation is passed in as a continuation
--     so that the fork can decide, per candidate and AFTER the continuation
--     has run, whether the fallback branch is reachable at all — see
--     'forkWithLazyFallback'. Passing @pure@ recovers the original
--     behaviour exactly: @(m1 '<|>' m2) '>>=' f@ distributes to
--     @(m1 '>>=' f) '<|>' (m2 '>>=' f)@ in this monad (bind concatenates
--     per-branch outcome lists in order), so threading the continuation
--     through the fork is observationally identical to sequencing after it.
--     With @pure@ every candidate succeeds, so the fallback is always
--     appended, as before.
--
-- The single-candidate and out-of-scope arms are untouched (in particular, a
-- single candidate is never filtered: its failures must surface exactly as
-- today).
resolveTermFiltered
  :: (TermKind -> Bool)
  -> (Type' Resolved -> Bool)
  -> Name
  -> ((Resolved, Type' Resolved) -> Check r)
  -> Check r
resolveTermFiltered p viab n kont = do
  options <- lookupRawNameInEnvironment (rawName n)
  case mapMaybe proc options of
    [] -> do
      v <- fresh (rawName n)
      n' <- setAnnResolvedType v Nothing n
      rn <- outOfScope n' v
      kont (rn, v)
    [(_t, x)] -> x >>= kont
    xs ->
      let
        kept = [ x | (t, x) <- xs, viab t ]
        fallback = do
          v <- fresh (rawName n)
          n' <- setAnnResolvedType v Nothing n
          xs' <- sequenceA (snd <$> xs)
          rn <- ambiguousTerm n' xs'
          pure (rn, v)
      in
        forkWithLazyFallback kept fallback kont
  where
    proc :: (Unique, Name, CheckEntity) -> Maybe (Type' Resolved, Check (Resolved, Type' Resolved))
    proc (u, o, KnownTerm t tk) | p tk = Just . (t,) $ do
      n' <-  setAnnResolvedType t (Just tk) n
      pure (Ref n' u o, t)
    proc _                             = Nothing

-- | Fork over the (pre-filtered) overload candidates, appending the
-- 'ambiguousTerm' fallback branch only when it is observable.
--
-- The plain shape @('choose' xs '<|>' fallback) '>>=' kont@ runs the
-- fallback branch unconditionally, and the fallback re-checks every argument
-- of the application against fresh inference variables ('matchFunTy''s
-- 'InfVar' case), which — combined with the per-candidate argument
-- re-checking — is what makes nested calls of a name with several meanings
-- exponential (#929). But the fallback branch's outcomes are only ever
-- /surfaced/ when the candidates produce zero viable outcomes
-- ('prune'\/'softprune' surface the LAST failure, which is fallback-derived)
-- or two or more ('prune' surfaces the curated ambiguity error, again
-- fallback-derived, and 'softprune' passes the whole list upward). With
-- EXACTLY ONE viable outcome, every consumer discards the failures:
-- 'softprune'\/'prune'\/'orElse' keep only the viable one, and 'quietly'
-- takes the first error-free one (a failure's error chain is permanent, so
-- no continuation can promote it to a success, and fallback-derived
-- outcomes always sit after candidate-derived ones, so a candidate failure
-- is never the surfaced last element). The fallback branch always fails (it
-- 'addError's before doing anything else), so it can never change the
-- viable count. Skipping it in the one-viable case is therefore
-- byte-invisible — and, because the decision is made after running only the
-- candidate branches, the fallback's expensive argument re-checking is never
-- forced on the happy path.
--
-- Viable means 'viableCandidate', the test every consumer above applies: a
-- success that carries only a warning counts. Counting only outcomes that
-- carry no diagnostic at all (as legalese\/l4-ide#169 first did, before its
-- consumers judged by severity) would see one success where 'prune' sees
-- two, skip the fallback, and turn its 'AmbiguousTermError' into an
-- 'InternalAmbiguityError'.
--
-- And the count is of the viable outcomes each one STANDS FOR
-- ('outcomeWeight'): a plural outcome ('CheckState.plural', 'mergeAlike') is
-- two viable outcomes run as one, and counts as two, as 'prune' and
-- 'softprune' count it. Counting it as one makes the same mistake: one
-- success where 'prune' sees two, and the fallback skipped. A function with
-- two meanings called on a CONSIDER over a name with two meanings then lost
-- the report that names the function ("multiple definitions for the
-- identifier f"; @WarningViableForkSpec@). legalese/l4-ide#683 on unstable
-- counts the same way.
--
-- The count is of the outcomes here, from the state at the fork. An error
-- reported before the fork is carried by every branch, so the one viable
-- outcome here is a failure for the 'softprune' of 'L4.TypeCheck.inferExpr',
-- which surfaces it with that error. The fallback would surface instead an
-- ambiguity of the name that is not there, so it is rightly skipped then too.
--
-- The one-viable test must run AFTER the caller's continuation (the
-- candidate branches can still fail inside 'matchFunTy'), which is why this
-- takes the continuation explicitly rather than composing with '>>='. It is
-- also only sound because nothing that can fail runs between the end of the
-- continuation and the 'softprune' of 'L4.TypeCheck.inferExpr', the one
-- place the continuation-taking caller is reached from.
forkWithLazyFallback :: forall a r. [Check a] -> Check a -> (a -> Check r) -> Check r
forkWithLazyFallback cands fallback kont =
  MkCheck $ \ e s ->
    let
      -- Counted relative to the state at the fork ('fromEntry').
      ks = runCheck (choose cands >>= kont) e (fromEntry s)
    in
      backToEntry s $ case sum (map outcomeWeight ks) of
        1 -> ks
        _ -> ks ++ runCheck (fallback >>= kont) e (fromEntry s)

resolveTerm :: Name -> Check (Resolved, Type' Resolved)
resolveTerm = resolveTerm' (const True)

_resolveSelector :: Name -> Check (Resolved, Type' Resolved)
_resolveSelector = resolveTerm' (== Selector)

resolveConstructor :: Name -> Check (Resolved, Type' Resolved)
resolveConstructor = resolveTerm' (== Constructor)

setAnnNlg ::
     (HasAnno a, AnnoToken a ~ PosToken, AnnoExtra a ~ Extension)
  => Nlg -> a -> Check a
setAnnNlg nlg a = withRange a $ \r -> do
  addNlgForSrcRange r nlg
  pure $ a & annoOf % annNlg ?~ nlg

setAnnResolvedType ::
     (HasAnno a, AnnoToken a ~ PosToken, AnnoExtra a ~ Extension)
  => Type' Resolved -> Maybe TermKind -> a -> Check a
setAnnResolvedType t k a = case rangeOf (getAnno a) of
  Just r -> do
    let info = TypeInfo t k
    addInfoForSrcRange r info
    pure $ a & annoOf % annInfo ?~ info
  -- A node the clause desugarer generated has no range, on purpose: it has no
  -- source to point at, and a range would put it in the position index that
  -- hover and go-to-definition search. Its type is still a fact about the
  -- node, and the ladder reads a DECIDE body's type off the node
  -- ('L4.Viz.Ladder.hasBooleanType'), so it is recorded ON the node and
  -- nowhere else: the position index and every diagnostic are as they were.
  Nothing
    | isJust (Optics.view annPmSynthetic (getAnno a)) -> do
        -- With the substitution so far applied: a group with no GIVETH is
        -- checked against a fresh type that its clauses have already fixed.
        t' <- applySubst t
        pure $ a & annoOf % annInfo ?~ TypeInfo t' k
    | otherwise -> pure a

setAnnResolvedKind ::
     (HasAnno a, AnnoToken a ~ PosToken, AnnoExtra a ~ Extension)
  => Kind -> a -> Check a
setAnnResolvedKind k a = withRange a $ \r -> do
  let info = KindInfo k
  addInfoForSrcRange r info
  pure $ a & annoOf % annInfo ?~ info

setAnnTypeVar ::
     (HasAnno a, AnnoToken a ~ PosToken, AnnoExtra a ~ Extension)
  => a -> Check a
setAnnTypeVar a = withRange a $ \r -> do
  let info = TypeVariable
  addInfoForSrcRange r info
  pure $ a & annoOf % annInfo ?~ info

withRange :: (HasAnno a, Applicative f) => a -> (SrcRange -> f a) -> f a
withRange a f = case rangeOf (getAnno a) of
  Nothing -> pure a
  Just r -> f r

setAnnNlgOfResolved :: Nlg -> Resolved -> Check Resolved
setAnnNlgOfResolved nlg = traverseResolved (setAnnNlg nlg)

setAnnResolvedTypeOfResolved :: Type' Resolved -> Maybe TermKind -> Resolved -> Check Resolved
setAnnResolvedTypeOfResolved t k = traverseResolved (setAnnResolvedType t k)

setAnnResolvedKindOfResolved :: Kind -> Resolved -> Check Resolved
setAnnResolvedKindOfResolved k = traverseResolved (setAnnResolvedKind k)

setAnnResolvedAsTypeVar :: Resolved -> Check Resolved
setAnnResolvedAsTypeVar = traverseResolved setAnnTypeVar

type ToResolved = Optics.GPlate Resolved

toResolved :: ToResolved a => a -> [Resolved]
toResolved = Optics.toListOf Optics.gplate

-- | Look up the entity a 'Resolved' refers to.
--
-- Returns 'Nothing' for an 'OutOfScope' sentinel *without* complaining: those
-- 'Unique's are minted fresh by 'outOfScope' \/ 'ambiguousTerm' \/
-- 'ambiguousType' and are deliberately never registered in the 'EntityInfo', so
-- a miss is expected error recovery after an already-reported name-resolution
-- failure — not an invariant violation. Reporting 'MissingEntityInfo' for them
-- turned every unresolved or ambiguous name into a spurious "this is an error
-- in this system and should be reported as a bug" (issue #920).
--
-- For every other 'Resolved' a miss really is an internal invariant violation
-- ('extendEnv' registers 'environment' and 'entityInfo' together, so every
-- 'Ref' \/ 'Def' unique has an entry), and we keep reporting it. After this
-- change, 'MissingEntityInfo' means what its message claims.
getEntityInfo :: Resolved -> Check (Maybe CheckEntity)
getEntityInfo r = do
  ei <- asks (.entityInfo)
  case Map.lookup (getUnique r) ei of
    Just (_n, ce) -> pure (Just ce)
    Nothing
      | isOutOfScope r -> pure Nothing
      | otherwise      -> do
          addError (MissingEntityInfo r)
          pure Nothing

-- | Given a substitution from uniques to types, substitute
-- all occurrences of the given uniques. There's no scoping
-- going on in this, because uniques are unique!
--
substituteType :: Map Unique (Type' Resolved) -> Type' Resolved -> Type' Resolved
substituteType _ (Type ann)               = Type ann
substituteType s t@(TyApp _ r []) =
  case Map.lookup (getUnique r) s of
    Nothing -> t
    Just t' -> t'
substituteType s (TyApp ann n ts)         =
  TyApp ann n (substituteType s <$> ts)
substituteType s (Fun ann onts t)         =
  Fun ann (substituteOptionallyNamedType s <$> onts) (substituteType s t)
substituteType _ (Forall ann ns t)        =
  Forall ann ns t -- TODO!! Inner Forall needs some form of alpha renaming.
substituteType _ (InfVar ann prefix i)    = InfVar ann prefix i
-- substituteType s (ParenType ann t)        = ParenType ann (substituteType s t)

substituteOptionallyNamedType :: Map Unique (Type' Resolved) -> OptionallyNamedType Resolved -> OptionallyNamedType Resolved
substituteOptionallyNamedType s (MkOptionallyNamedType ann mn t) =
  MkOptionallyNamedType ann mn (substituteType s t)

-- | A class for applying the subsitution on inference variables exhaustively.
--
-- Note that we currently are applying the substitution late, which means we have
-- to recursively apply it.
--
class ApplySubst a where
  applySubst :: a -> Check a

instance ApplySubst (Type' Resolved) where
  applySubst (Type  ann)       = pure (Type ann)
  applySubst (TyApp ann n ts)  = TyApp ann n <$> traverse applySubst ts
  applySubst (Fun ann onts t)  = Fun ann <$> traverse applySubst onts <*> applySubst t
  applySubst (Forall ann ns t) = Forall ann ns <$> applySubst t
  applySubst (InfVar ann rn i) = do
    s <- use #substitution
    case Map.lookup i s of
      Nothing -> pure (InfVar ann rn i)
      Just t  -> do
        -- we actually modify the substitution so that we don't do the same work many times if the same variable occurs often
        -- we are still traversing every time though; we could do better
        t' <- applySubst t
        modifying #substitution (Map.insert i t')
        pure t'

instance ApplySubst (OptionallyNamedType Resolved) where
  applySubst (MkOptionallyNamedType ann mn t) = MkOptionallyNamedType ann mn <$> applySubst t

-- | The type 'applySubst' makes of a type, read off a snapshot of the
-- substitution. Only the path compression 'applySubst' writes back is left
-- out, and that changes no answer: it saves later lookups, and every reader
-- of the substitution chases it to the end.
--
-- For a structure that is only read, this is the cheap way to resolve the
-- types in it. 'applySubst' through 'gplate' rebuilds every node of the
-- structure inside 'Check', annotations and tokens included, and holds the
-- rebuilt nodes as closures until they are read; @'Optics.over' ('gplate'
-- \@('Type'' 'Resolved')) ('substituteInfVars' s)@ rebuilds a node when it
-- is read.
substituteInfVars :: Substitution -> Type' Resolved -> Type' Resolved
substituteInfVars s = go
  where
    go = \ case
      Type ann       -> Type ann
      TyApp ann n ts -> TyApp ann n (map go ts)
      Fun ann onts t -> Fun ann (map goNamed onts) (go t)
      Forall ann ns t -> Forall ann ns (go t)
      InfVar ann rn i -> maybe (InfVar ann rn i) go (Map.lookup i s)
    goNamed (MkOptionallyNamedType ann mn t) = MkOptionallyNamedType ann mn (go t)

instance ApplySubst CheckError where
  applySubst = traverseOf (gplate @(Type' Resolved) @CheckError) applySubst

instance ApplySubst CheckErrorContext where
  applySubst = traverseOf (gplate @(Type' Resolved) @CheckErrorContext) applySubst

-- | The context is resolved lazily ('substituteInfVars'), and only when it
-- holds a type the substitution changes ('contextChanges'); otherwise it is
-- kept as it is. It is the syntax that was being checked when the
-- diagnostic was raised, as written, so it can be a whole definition, such
-- as a CONSIDER of thousands of arms for a warning about that CONSIDER, and
-- each level of it holds the levels inside it. 'applySubst' rebuilt all of
-- it, for each diagnostic raised inside it, whether anything read it or
-- not; rebuilt lazily, it is still rebuilt in full where the diagnostics
-- are forced, as the language server's rules force them, and a copy per
-- level made a CONSIDER nested 600 deep, warned about at the innermost
-- level, peak at 520 MB. Kept, it is shared.
instance ApplySubst CheckErrorWithContext where
  applySubst (MkCheckErrorWithContext e ctx) = do
    e' <- applySubst e
    s <- use #substitution
    let ctx'
          | contextChanges s ctx = Optics.over (gplate @(Type' Resolved)) (substituteInfVars s) ctx
          | otherwise = ctx
    pure (MkCheckErrorWithContext e' ctx')

-- | Whether 'substituteInfVars' changes a type in this context. A context is
-- syntax as written, over 'Name's, so a 'Type'' 'Resolved' can only sit in
-- an annotation's extras (its 'resolvedInfo', or the names of a resolved
-- annotation); each annotation's extras are searched, and the syntax around
-- them is walked only as far as its annotations, never into their tokens,
-- which are most of it.
contextChanges :: Substitution -> CheckErrorContext -> Bool
contextChanges s =
  Optics.anyOf (gplate @Anno) \ (a :: Anno) ->
    Optics.anyOf (gplate @(Type' Resolved) @Extension) (substitutionChanges s) (Optics.view annoExtra a)

-- | Whether 'substituteInfVars' changes this type: whether it mentions an
-- inference variable the substitution binds.
substitutionChanges :: Substitution -> Type' Resolved -> Bool
substitutionChanges s = go
  where
    go = \ case
      Type _         -> False
      TyApp _ _ ts   -> any go ts
      Fun _ onts t   -> any (go . optionallyNamedTypeType) onts || go t
      Forall _ _ t   -> go t
      InfVar _ _ i   -> Map.member i s

instance ApplySubst EntityInfo where
  applySubst = traverse (\(n, entity) -> (n, ) <$> applySubst entity)

instance ApplySubst CheckEntity where
  applySubst = traverseOf (gplate @(Type' Resolved)) applySubst

-- | Every type an expression carries, in its annotations and in any local
-- signatures. Needed when an expression leaves the module that checked it: an
-- importer starts from an EMPTY substitution (see @LSP.L4.Rules@), so an imported
-- body's inference variables can only be resolved with its own module's
-- substitution, applied before it is moved (@l4 verify@ reading a call through).
instance ApplySubst (Expr Resolved) where
  applySubst = traverseOf (gplate @(Type' Resolved)) applySubst

-- | Checks that two resolved names refer to the same unique.
ensureSameRef :: Resolved -> Resolved -> Check Bool
ensureSameRef r1 r2 =
  pure (getUnique r1 == getUnique r2)

optionallyNamedTypeType :: OptionallyNamedType n -> Type' n
optionallyNamedTypeType (MkOptionallyNamedType _ _ t) = t

-- | Biased choice. Only takes the second option if the first fails.
--
orElse :: Check a -> Check a -> Check a
orElse m1 m2 = do
  MkCheck $ \ e s ->
    let
      candidates = runCheck m1 e s
    in
      case filter (viableCandidate . fst) candidates of
        [] -> runCheck m2 e s
        xs -> xs

-- | 'orElse' that reports the first option's failure when the second fails too.
orElseFirst :: Check a -> Check a -> Check a
orElseFirst m1 m2 =
  MkCheck $ \ e s ->
    let
      viable = filter (viableCandidate . fst)
      first' = runCheck m1 e s
    in
      case (viable first', viable (runCheck m2 e s)) of
        ([], others@(_ : _)) -> others
        _                    -> first'

-- | Run the computation, then the follow-up on its result, but along an
-- outcome of the computation only if that outcome reports no error
-- ('viableCandidate'). Along an outcome that does, the follow-up does not run,
-- so a note that describes the computation as a success is not written beside
-- the error that says it was not.
--
-- The test sees what the computation itself reports. An error reported before
-- it started is not in view, and does not stop the follow-up.
afterIfClean :: Check a -> (a -> Check ()) -> Check a
afterIfClean m k =
  MkCheck $ \ e s ->
    concatMap
      (\ (w, s') ->
        if viableCandidate w
          then distributeWith (fmap (\ a -> runCheck' e s' (k a *> pure a)) w)
          else [(w, s')])
      (runCheck m e s)

-- | Run the computation, then, along each outcome of it that reports a
-- diagnostic the predicate picks out, replace that outcome's result with what
-- the follow-up makes of it. The diagnostics stay: the follow-up changes what
-- the outcome says to the code that reads it, never whether it reports them.
--
-- Like 'afterIfClean', the test sees what the computation itself reports.
afterIfReported :: (CheckError -> Bool) -> Check a -> (a -> Check a) -> Check a
afterIfReported picks m k =
  MkCheck $ \ e s ->
    concatMap
      (\ (w, s') ->
        if any (\ (MkCheckErrorWithContext x _) -> picks x) (fst (runWith w))
          then distributeWith (fmap (\ a -> runCheck' e s' (k a)) w)
          else [(w, s')])
      (runCheck m e s)

-- | Allow the subcomputation to have at most one result.
--
-- NOTE: This backtracking search is type-directed and prunes only after it
-- sees a second success. If surface code leaves obvious disambiguators out
-- (e.g. missing `day/month/year` helpers while overloading `+/-/<` on DATE
-- and NUMBER) the candidate space can balloon and appear to “hang” before we
-- finally report ambiguity/out-of-scope. Keep cheap, unambiguous helpers in
-- libraries to keep this search from going quadratic in practice.
prune :: forall a. Check a -> Check a
prune m = do
  ctx <- asks (.errorContext)
  MkCheck $ \ env s0 ->
    let
      -- A plural outcome ('mergeAlike') is read as the two it stands for,
      -- counted relative to the state the prune was entered with
      -- ('fromEntry').
      candidates :: [(With CheckErrorWithContext a, CheckState)]
      candidates = expandPlural (runCheck m env (fromEntry s0))

      proc []       = [] -- should never occur
      proc [a]      = [a]
      proc (a : cs)
        | viableCandidate (fst a) = procViable a cs
        | otherwise               = procFailed a cs

      -- We have a (possibly warning-carrying) success, we don't want a second one
      procViable a []       = [a]
      procViable a (c : cs)
        | viableCandidate (fst c) =
            if all (viableCandidate . fst) cs
              then [first (With (MkCheckErrorWithContext InternalAmbiguityError ctx)) a]
              -- NOTE: in the case of ambiguity errors, the ambiguity error will always occur as
              -- the last element in the list
              else [last (c : cs)]
        | otherwise = procViable a cs

      -- We have a failure, we're still looking for a success, and prefer the last failure
      procFailed a []       = [a]
      procFailed _ (c : cs)
        | viableCandidate (fst c) = procViable c cs
        | otherwise               = procFailed c cs

    in
      -- What comes out of a prune is one outcome, and it carries the flag it
      -- was entered with and no other. The outcomes merged INSIDE the prune
      -- have been counted here: a plural viable outcome is read as the two it
      -- stands for, so it is never the single viable answer, and the one
      -- outcome that would otherwise leave with such a flag is the ambiguity
      -- of an all-viable list, a failure. The flag it was entered with belongs to
      -- the path around the prune (a merge further out, still to be counted
      -- by the consumer that made it), and goes back as it came. A top-level
      -- declaration is entered with no flag, so its state goes on to the next
      -- declaration with none.
      map (\ (w, st) -> (w, st { plural = s0.plural })) (proc candidates)

-- | Prune to one result if there's a clearly best one at this point,
-- but don't force it.
--
softprune :: forall a. Check a -> Check a
softprune = softpruneWith (\ _ os -> os)

-- | 'softprune' that also runs as one the outcomes that nothing after it can
-- tell apart ('mergeAlike'), given the key of a VALUE: two values with the same
-- key cannot be told apart by anything that reads it. For the check of an
-- expression whose result the caller embeds in a larger one, which is all
-- 'L4.TypeCheck.checkExpr' does with it, the key is 'L4.TypeCheck.headKey'.
--
-- The viable outcomes of a name with two meanings that both check are all kept
-- by 'softprune', so that something later can decide between them, and each
-- of them runs the rest of the enclosing expression. So do the failures that
-- come with them (the name's fallback, and the candidates that did not fit),
-- since a check cannot see that the path it is on has already failed. A chain
-- of n such names cost the number of outcomes of one use, to the power n; and
-- all but one of those paths is thrown away at the end, where 'prune' reads
-- two or more viable outcomes as an ambiguity and shows the LAST outcome,
-- which none of them is.
softpruneAlike :: forall a k. Ord k => (a -> k) -> Check a -> Check a
softpruneAlike key = softpruneWith (mergeAlike key)

softpruneWith
  :: forall a. (CheckState -> [(With CheckErrorWithContext a, CheckState)] -> [(With CheckErrorWithContext a, CheckState)])
  -> Check a -> Check a
softpruneWith merge m =
  MkCheck $ \ env st ->
    let
      -- Counted relative to the state the softprune was entered with
      -- ('fromEntry').
      candidates :: [(With CheckErrorWithContext a, CheckState)]
      candidates = runCheck m env (fromEntry st)
    in
      -- The failures before the first viable outcome are dropped, as is every
      -- failure when exactly one viable outcome (counting a plural one as
      -- two) follows; with none, the last failure is kept.
      backToEntry st $ case dropWhile ((== 0) . outcomeWeight) candidates of
        [] -> case candidates of
                [] -> []
                _  -> [last candidates]
        a : rest
          | outcomeWeight a >= 2 || any ((> 0) . outcomeWeight) rest -> merge st candidates
          | otherwise -> [a]

-- | Run each group of outcomes that nothing after the 'softprune' can tell
-- apart as one.
--
-- What a check passes on to what follows it is the substitution on the
-- inference variables that already existed when it began, and the value it
-- returns. Two outcomes alike in those are not told apart by anything after
-- them: what follows runs the same on both. That holds only as far as what
-- follows reads these and nothing else, so the places that read more are
-- listed here:
--
-- * The editor's maps ('infoMap' and the like) differ, and are not read by the
--   checker. The unique supply differs, and only mints fresh names.
--
-- * The value is only embedded in a larger expression. On unstable, where
--   this comes from (legalese/l4-ide#683), the body of a nullary definition is
--   also read back to find the actor of a deontic action; main has no such
--   reader, but the key of a value ('L4.TypeCheck.headKey') is kept as it is
--   there, which only ever merges less.
--
-- * The callers that read the head of the value call 'L4.TypeCheck.checkExprExact',
--   which never merges.
--
-- * Viable outcomes alike are replaced by the first of them, marked plural
--   ('CheckState.plural'), which every count of viable outcomes reads as two.
--   Both go on to succeed or both go on to fail, and a name with two meanings
--   that both check is ambiguous, in one way, however many of its uses follow.
--
-- * Failures alike are replaced by the last of them. A failure is counted by
--   nothing; the one outcome of a search 'prune' shows when it finds nothing
--   to choose is the last, and nothing that follows a failure can make it
--   succeed. A check does not see the failure that came before it, so each
--   failure of an early use of a name was running the later uses all over
--   again.
--
-- Classes are made by what the outcomes DO, never by what they say: an
-- outcome that carries a warning and one that carries none are alike if they
-- leave the same substitution, and a viable outcome is never alike a failure.
--
-- Nothing is merged unless the LAST outcome is a failure, and it is then the
-- last of its class. A fork with two or more viable outcomes always ends with
-- its fallback, a failure, and then what 'prune' shows for an ambiguity is the
-- last outcome of the whole search, which merging leaves where it was. A list
-- that ends in a viable outcome ('orElse' and 'quietly' make such lists) would
-- show a different outcome if the viable ones were merged, so it is left as it
-- is.
--
-- The classes are found by sorting the outcomes by key, not by comparing each
-- outcome with the leader of every class: where nothing can be merged, this is
-- called on a list that is exponentially long, and comparing in pairs costs
-- more than the search itself.
mergeAlike
  :: forall a k. Ord k
  => (a -> k)
  -> CheckState
  -> [(With CheckErrorWithContext a, CheckState)]
  -> [(With CheckErrorWithContext a, CheckState)]
mergeAlike valueKey s0 outcomes
  | null outcomes || viableCandidate (fst (last outcomes)) = outcomes
  | all ((== 1) . length) classes = outcomes
  | otherwise =
      [ (w, if plural' then st { plural = True } else st)
      | (i, (w, st)) <- indexed
      , Just plural' <- [Map.lookup i kept]
      ]
  where
    indexed = zip [0 :: Int ..] outcomes

    valueOf = snd . runWith

    -- The members of each class, the latest first. An outcome with no state
    -- key is in a class of its own.
    classes :: Map (Either Int (Bool, k, StateKey)) [Int]
    classes = foldl' classify Map.empty indexed

    classify acc (i, (w, st)) =
      let key = case stateKey s0 st of
            Nothing -> Left i
            Just sk -> Right (viableCandidate w, valueKey (valueOf w), sk)
      in Map.insertWith (<>) key [i] acc

    -- The outcome that stands for each class, and whether it is plural: the
    -- first of a class of viable outcomes, the last of a class of failures.
    kept :: Map Int Bool
    kept = Map.fromList
      [ if viableAt earliest then (earliest, length members > 1) else (latest, False)
      | members@(latest : _) <- Map.elems classes
      , let earliest = last members
      ]

    viableAt i = maybe False (viableCandidate . fst) (Map.lookup i byIndex)
    byIndex = Map.fromList indexed

-- | What the check passes on to what follows it, as a key: two outcomes of one
-- search that started from the state @s0@ and have the same key, both viable or
-- both failures, leave it alike in everything the check passes on
-- ('mergeAlike'): the substitution on the inference variables that existed in
-- @s0@. That is the types the substitution makes of the variables the outcome
-- bound, and an outcome that bound one to a type that holds a variable made
-- since has no key, because there is no telling whether two outcomes made the
-- same one. In doubt there is no key, and the outcome is kept as it was.
--
-- (Unstable's key also holds a count of deferred choices, and refuses an
-- outcome that recorded a definition's body or a section path; main's
-- 'CheckState' has none of the three.)
newtype StateKey = MkStateKey
  { bound :: [(Int, TypeKey)]
  }
  deriving stock (Eq, Ord)

stateKey :: CheckState -> CheckState -> Maybe StateKey
stateKey s0 s
  | s.bindLogLen < s0.bindLogLen             = Nothing
  | any (mentionsFrom s0.supply . snd) bound = Nothing
  | otherwise = Just (MkStateKey bound)
  where
    -- The variables that existed in @s0@ and were bound since, by index.
    -- Variables made since cannot be seen by what follows except through these.
    bound :: [(Int, TypeKey)]
    bound =
      [ (i, resolved i)
      | i <- Set.toAscList (Set.fromList (filter (< s0.supply) (take (s.bindLogLen - s0.bindLogLen) s.bindLog)))
      ]

    resolved i = typeKey (substituteInfVars s.substitution (InfVar emptyAnno (NormalName "alike") i))

    mentionsFrom n = \ case
      TyKType       -> False
      TyKApp _ ks   -> any (mentionsFrom n) ks
      TyKFun ks k   -> any (mentionsFrom n) ks || mentionsFrom n k
      TyKForall _ k -> mentionsFrom n k
      TyKInfVar i   -> i >= n

-- | A type as a key that can be compared and sorted: its shape, with names
-- reduced to their 'Unique's and annotations dropped. (From unstable, where it
-- came with 29ace1c81; 'stateKey' needs it.)
data TypeKey
  = TyKType
  | TyKApp Unique [TypeKey]
  | TyKFun [TypeKey] TypeKey
  | TyKForall Int TypeKey
  | TyKInfVar Int
  deriving stock (Eq, Ord, Show)

typeKey :: Type' Resolved -> TypeKey
typeKey = \ case
  Type _        -> TyKType
  TyApp _ r ts  -> TyKApp (getUnique r) (typeKey <$> ts)
  Fun _ onts t  -> TyKFun (typeKey . optionallyNamedTypeType <$> onts) (typeKey t)
  Forall _ ns t -> TyKForall (length ns) (typeKey t)
  InfVar _ _ i  -> TyKInfVar i

-- | Bind an unbound inference variable, and record that it was bound
-- ('CheckState.bindLog'). The only way to bind one.
bindInfVar :: Int -> Type' Resolved -> Check ()
bindInfVar i t =
  modifying' #substitution (Map.insert i t)
    >> modifying' #bindLog (i :)
    >> modifying' #bindLogLen (+ 1)

-- | Set the 'CheckErrorContext' for the given scope.
errorContext :: (CheckErrorContext -> CheckErrorContext) -> Check a -> Check a
errorContext errorCtx =
  local (\env -> env { errorContext = errorCtx env.errorContext })

-- | Push a new 'Section' Name onto the stack.
-- This is used for exposing qualified names during type checking.
pushSection :: NonEmpty Text -> Check a -> Check a
pushSection rawSectionName =
  local (\env -> env { sectionStack = env.sectionStack <> [rawSectionName] })

-- ------------------------------------
-- Scope Manipulation
-- ------------------------------------

-- | Make the given 'CheckInfo' known in the given scope.
extendKnown :: CheckInfo -> Check a -> Check a
extendKnown ci =
  extendKnownMany [ci]

-- | Make many 'CheckInfo's known for the given scope, marking them as lexical
-- LOCAL bindings (parameters, WHERE\/LET, pattern variables, type variables).
-- Use 'extendKnownGlobalMany' instead for module-level bindings.
extendKnownMany :: [CheckInfo] -> Check a -> Check a
extendKnownMany cis = do
  local (markLocalBindings cis . extendEnv cis)

-- | Like 'extendKnownMany', but does NOT mark the bindings as locals. Used for
-- the names a module defines at its top level.
extendKnownGlobalMany :: [CheckInfo] -> Check a -> Check a
extendKnownGlobalMany cis = do
  local (extendEnv cis)

-- | Record the 'Unique's of the given 'CheckInfo's as in-scope lexical locals.
markLocalBindings :: [CheckInfo] -> CheckEnv -> CheckEnv
markLocalBindings cis env =
  env { localBindings = foldl' insertCi env.localBindings cis }
  where
    insertCi :: Set Unique -> CheckInfo -> Set Unique
    insertCi acc ci = foldl' (\s r -> Set.insert (getUnique r) s) acc ci.names

-- | Extend the scope of the 'CheckEnv' with all '[CheckInfo]'.
--
-- Inside a body ('scopeDepth' above 0) the new bindings are one scope deeper
-- than those before them, and their depth is recorded ('bindingDepths').
extendEnv :: [CheckInfo] -> CheckEnv -> CheckEnv
extendEnv cis env0 =
  foldl' goCheckInfo env cis
 where
  env
    | env0.scopeDepth > 0 = env0 { scopeDepth = env0.scopeDepth + 1 }
    | otherwise = env0

  goCheckInfo :: CheckEnv -> CheckInfo -> CheckEnv
  goCheckInfo e ci =
    foldl' (goResolved ci.checkEntity) e ci.names

  goResolved :: CheckEntity -> CheckEnv -> Resolved -> CheckEnv
  goResolved ce e a = MkCheckEnv
    { environment = Map.alter proc (rawName n) e.environment
    , entityInfo = Map.insert u (n, ce) e.entityInfo
    , moduleUri = e.moduleUri
    , limits = e.limits
    , errorContext = e.errorContext
    , functionTypeSigs = e.functionTypeSigs
    , declTypeSigs = e.declTypeSigs
    , declareDeclarations = e.declareDeclarations
    , assumeDeclarations = e.assumeDeclarations
    , mixfixRegistry = e.mixfixRegistry
    , sectionImports = e.sectionImports
    , membersOutOfScope = e.membersOutOfScope
    , computedFields = e.computedFields
    , sectionStack = e.sectionStack
    , localBindings = e.localBindings
    , actionPatternPos = e.actionPatternPos
    , unlessOperand = e.unlessOperand
    , scopeDepth = e.scopeDepth
    , bindingDepths =
        if e.scopeDepth > 0 then Map.insert u e.scopeDepth e.bindingDepths else e.bindingDepths
    }
    where
      u :: Unique
      n :: Name
      (u, n) = getUniqueName a

      proc :: Maybe [Unique] -> Maybe [Unique]
      proc Nothing   = Just [u]
      proc (Just xs) = Just (u : xs)

makeKnown :: Resolved -> CheckEntity -> CheckInfo
makeKnown a =
  makeKnownMany [a]

makeKnownMany :: [Resolved] -> CheckEntity -> CheckInfo
makeKnownMany rs ce =
  MkCheckInfo
    { names = rs
    , checkEntity = ce
    }

-- -------------------------------------
-- Smart constructors for Resolved names
-- -------------------------------------

def :: Name -> Check Resolved
def n = do
  u <- newUnique
  pure (Def u n)

-- | Introduce the new name as a defining occurrence of an alias of an already existing name.
defAka :: Resolved -> Name -> Check Resolved
defAka r n = do
  let u = getUnique r
  pure (Def u n)

ref :: Name -> Resolved -> Check Resolved
ref n a =
  let
    (u, o) = getUniqueName a
  in
    pure (Ref n u o)
