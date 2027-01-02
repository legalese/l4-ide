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
import L4.Cycles.Warning (CycleTrouble (..), CycleWarning (..), MarkNote (..))
import L4.Lexer (PosToken, FixityDirection)
import L4.Lint.Endings (EndingNotice (..))
import L4.Lint.SiblingReads (CopiesOfARule (..), SiblingRead (..))
import L4.Parser.SrcSpan (SrcRange(..), SrcPos)
import L4.Syntax
import L4.TypeCheck.Environment.TH (builtinUri)
import L4.TypeCheck.With
import qualified L4.Utils.IntervalMap as IV
import L4.Mixfix (MixfixInfo(..))
import L4.Names (OpenedBinderDecl (..), OpenedFieldCapture (..), OpenedFieldCollision (..), OpenedFieldShadow (..), PhraseOpening (..), SectionBinderDecl)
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

-- | For each defined 'Unique', the section stack (module root down to the
-- innermost enclosing section) at the point it was registered; absence means
-- top level. See the 'sectionPaths' field of 'CheckState'.
--
-- A 'Unique' embeds its defining module ('MkUnique'), so the maps of two
-- modules have disjoint key sets and 'Map.union' across an import boundary
-- cannot collide. That is what lets an importer carry its dependencies' paths
-- beside its own — see 'L4.Import.Resolution.combineResolvedImports'.
type SectionPaths = Map Unique [NonEmpty Text]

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
    , constBodies  :: !(Map Unique ([Resolved], Expr Resolved))
      -- ^ Bodies of @DECIDE@/@MEANS@ definitions, with their inputs, captured as
      -- they are checked: every nullary one (an empty list of inputs), and the
      -- top-level rules of this file (not those of an import). Used by the
      -- rung-3 value-level actor-agreement check to recover an action's actor
      -- field from its definition, and to read through a call to a rule.
    , sectionPaths :: !SectionPaths
    -- ^ For each defined 'Unique', the section stack (path from the module root
    -- down to the innermost enclosing section) at the point it was registered.
    -- Absence means the binding is top-level (empty section path). Used by
    -- 'resolveTerm'' and 'resolveType' to prefer the nearest enclosing section
    -- when resolving unqualified names (lexical scoping / shadowing).
    --
    -- Seeded, before this module is checked, with the paths of every binding
    -- reachable through its imports, so an imported name can be named under the
    -- section that defines it. Those entries are read by 'sectionQualified'
    -- (diagnostics) ONLY: both proximity readers, 'ancestorProximity' and
    -- 'selectByProximity', test the candidate's module URI before they consult
    -- this map, so an imported 'Unique' never reaches the lookup and cross-module
    -- candidates stay co-equal for overload resolution (spec §5.5, FIX C).
    , deferredChoices :: !Int
    -- ^ How many times THIS branch of the nondeterministic search resolved a
    -- name to a not-yet-inferred binding off the reference's section ancestry
    -- while a binding on the ancestry was available (spec §12, FIX D; see
    -- 'resolveTermFilteredIn'). Only ever compared between the outcomes of one
    -- 'prune', which all start from the same state, so the absolute value is
    -- meaningless and is never reset: 'prune' prefers the viable outcome with
    -- the fewest such choices when exactly one has the fewest.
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
    -- state are a prefix of the log, which is how 'alikeStates' finds them
    -- without comparing two substitutions in full.
    , bindLogLen :: !Int
    , overloadedCallees :: !(Map Unique [Type' Resolved])
    -- ^ For each callee THIS branch of the nondeterministic search chose from
    -- among several candidates that were all still in the running
    -- ('resolveTermFilteredIn'), the types of the OTHER candidates, so that a
    -- named application of it can tell whether its name is an overload for the
    -- inputs it names. A named site whose callee has such a rival takes a
    -- @TYPICALLY@ default only if no rival could take the inputs the site
    -- writes ('L4.TypeCheck.siteTakesNoDefault'): R8 does not rule on
    -- overloads, and letting a default decide which overload an under-specified
    -- site means would change a site that was ambiguous into one that quietly
    -- picks a rule and runs it on a presumed value (review silent F3,
    -- 2026-10-03; narrowed by decision O3, 2026-10-11).
    --
    -- It is cleared before each named application resolves its callee and read
    -- straight after ('L4.TypeCheck.inferExpr', @AppNamed@), so it describes
    -- that site and no other (review silent N3). Why the types and not a flag:
    -- whether another candidate is a rival depends on the site, since a record
    -- field selector takes no named inputs and a bare definition takes only
    -- section binders (review silent N2), and whether a rival COULD TAKE the
    -- site depends on the types of the inputs it names.
    , openedPhraseReads :: !(Set SrcRange)
    -- ^ Where the names in phrases are that the checker read as an opened
    -- field ('CheckEnv.openedPhraseItems'), so that the collision or the
    -- shadowed definition each one means is reported, once the module is
    -- checked. Every outcome of a search reads a phrase the same way, so
    -- this is not part of what tells outcomes apart ('stateKey').
    , openedCaptures :: ![OpenedFieldCapture]
    -- ^ The bare reads of a field whose input the checker did not find
    -- under the input's name ('L4.TypeCheck.checkOpenedRead'), reported
    -- once the module is checked. Not part of 'stateKey' either.
    , libraryChoices :: ![Maybe SrcRange]
    -- ^ Where THIS branch of the nondeterministic search gave a built-in name
    -- its meaning from another module, where the built-in one was also in the
    -- running ('resolveTermFilteredIn'). 'prune' compares how many there are,
    -- as it compares 'deferredChoices', and reads the places to tell which of
    -- the 'builtinChoices' were contested. Not part of 'stateKey': outcomes
    -- that differ only here bind alike, so both meanings fit the operands, and
    -- 'reachesRival' holds wherever either took the built-in one.
    , builtinChoices :: ![BuiltinChoice]
    -- ^ The times this branch took the built-in meaning instead, latest first,
    -- since the 'prune' it is in was entered.
    , defaultedBuiltins :: ![BuiltinChoice]
    -- ^ The 'builtinChoices' of the outcomes that 'prune' took because they
    -- gave the fewest names a meaning from another module. A later declaration
    -- can still say what an input is, so they are checked again once the module
    -- is ('unsettledBuiltinChoice'). Not part of 'stateKey'.
    , deferralMemo :: !(Maybe ((Int, Int), Bool))
    -- ^ The last answer of 'deferralPossible', with the sizes of
    -- 'sectionPaths' and of the environment's entity table it was found at
    -- (neither shrinks, and every name of a module is in both before its first
    -- rule is checked), so that it is found once and not for each top-level
    -- declaration. Not part of what tells outcomes apart ('stateKey'): an
    -- outcome that lacks it finds it again.
    , keptNames :: !(Map (SrcRange, RawName) KeptName)
    -- ^ The places where a name written with inputs after it was read as an
    -- input or local of no written type, although a meaning from outside the
    -- rule could have been applied there (legalese\/l4-ide#1567). Read once
    -- the module is checked, for a note beside its errors
    -- ('OutsideMeaningNotTaken'). Nothing that chooses a meaning reads it, and
    -- it is not part of 'stateKey': the note is about where a name stands.
    }
  deriving stock (Generic)

-- | A name that an input or local kept, although a meaning from outside the
-- rule could have been applied ('CheckState.keptNames').
data KeptName = MkKeptName
  { written :: !Name
    -- ^ the name as written where the inputs are written after it
  , keepers :: !(Set Unique)
    -- ^ the inputs and locals that kept it
  , others  :: !(Map Unique Resolved)
    -- ^ the meanings from outside the rule that could have been applied
  }

-- | What the note beside the errors of a module says where an input or local
-- kept a name ('OutsideMeaningNotTaken', legalese\/l4-ide#1567).
data OutsideNote = MkOutsideNote
  { usedName :: !Name
    -- ^ as written where the inputs are written after it
  , keptAs   :: !KeptAs
  , meanings :: ![OutsideMeaning]
  }
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | What kept the name, and so what its author can write to get another
-- meaning. Any of them can be given another name.
data KeptAs
  = KeptInput
    -- ^ an input with no type written, on which one can be written
  | KeptDefinition
    -- ^ a @WHERE@ definition with no @GIVETH@, over which one can be written
  | KeptOtherName
    -- ^ a name from a @LET@, a pattern, an @EVERY@ or an @ASSUME@ in the rule,
    -- or more than one name of the rule
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | A meaning of a name from outside the rule, as the note names it.
data OutsideMeaning = MkOutsideMeaning
  { sort   :: !TermKind
  , ofType :: !(Maybe Name)
    -- ^ the type that a constructor or field belongs to
  , at     :: !(Maybe SrcRange)
    -- ^ where it is defined; nothing for a built-in one
  }
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | One use of a built-in name that another module also gives a meaning, where
-- the branch took the built-in one.
data BuiltinChoice = MkBuiltinChoice
  { used       :: !Name
  , candidates :: ![(Resolved, Type' Resolved)]
    -- ^ every meaning that was in the running, for the report
  , operands   :: ![Type' Resolved]
    -- ^ the types the built-in meaning gives its inputs, as this branch knows
    -- them
  , rivals     :: ![Type' Resolved]
    -- ^ the types of the meanings from other modules
  , at         :: !CheckErrorContext
  , decided    :: !Bool
    -- ^ whether taking the built-in meaning settled something: another viable
    -- outcome of the same 'prune' took a meaning from another module here
  }
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | Where the expression being checked is: how one use of an operator is told
-- from another, since the operator's own name has no place in the source.
operatorSite :: CheckErrorContext -> Maybe SrcRange
operatorSite = \ case
  WhileCheckingExpression e _ -> rangeOf e
  WhileCheckingDecide _ up -> operatorSite up
  WhileCheckingDeclare _ up -> operatorSite up
  WhileCheckingAssume _ up -> operatorSite up
  WhileCheckingPattern _ up -> operatorSite up
  WhileCheckingType _ up -> operatorSite up
  None -> Nothing

-- | The head of a type, through type synonyms: the type it is at the outermost
-- level, or nothing where that is not yet known or is one of @wild@.
operandTypeHead :: EntityInfo -> Substitution -> Set Unique -> Type' Resolved -> Maybe Unique
operandTypeHead entities subst wild = go (64 :: Int) . substituteInfVars subst
  where
    go 0 _ = Nothing
    go n (TyApp _ r args)
      | getUnique r `Set.member` wild = Nothing
      | Just (_, KnownType _ params (Just body)) <- Map.lookup (getUnique r) entities =
          go (n - 1) $ substituteInfVars subst $
            substituteType (Map.fromList (zip (map getUnique params) args)) body
      | otherwise = Just (getUnique r)
    go _ _ = Nothing

-- | Does one of the other meanings take, at some position, the type that the
-- built-in choice has there? Such a meaning is not passed over: @DATE + NUMBER@
-- and @NUMBER + DATE@ each share a number with the built-in @+@, so where
-- nothing else says what the operands are the name stays ambiguous, while a
-- meaning on two sets shares nothing with it. An input of a meaning that takes
-- any type counts as shared with anything.
reachesRival :: EntityInfo -> Substitution -> BuiltinChoice -> Bool
reachesRival entities subst c = any reaches c.rivals
  where
    reaches = go Set.empty
    go wild (Forall _ ns t) = go (wild <> Set.fromList (map getUnique ns)) t
    go wild (Fun _ params _) =
      length params == length c.operands
        && or (zipWith fits [ t | MkOptionallyNamedType _ _ t <- params ] c.operands)
      where
        fits p o = case operandTypeHead entities Map.empty wild p of
          Nothing -> True
          h -> operandTypeHead entities subst Set.empty o == h
    go _ _ = False

-- | A built-in choice that 'prune' made and that the finished module does not
-- bear out: an operand turned out to be what another meaning takes, or nothing
-- ever said what it is.
unsettledBuiltinChoice :: EntityInfo -> Substitution -> BuiltinChoice -> Bool
unsettledBuiltinChoice entities subst c =
  reachesRival entities subst c || any unknown c.operands
  where
    unknown o = case substituteInfVars subst o of
      InfVar {} -> True
      _ -> False

-- | The inputs of rules that state no type for them, whose type came from
-- reading an operator as the built-in one where a library also gives it a
-- meaning (legalese/l4-ide#1526), keyed by the rule and the input's position
-- from 1, with the words that say how, for a mismatch at a use.
type OperatorInputs = Map (Unique, Int) Text

data CheckErrorWithContext =
  MkCheckErrorWithContext
    { kind    :: !CheckError
    , context :: !CheckErrorContext
    }
  deriving stock (Eq, Generic, Show)
  deriving anyclass (NFData)

-- | Why @T WITHAL@ cannot be read as a record built from its defaults.
data WithalMisuse
  = WithalOnRule Bool
    -- ^ @T@ is a rule or a field selector, not a record. The flag is @True@ for
    -- a rule every input of which has a @TYPICALLY@ default: no call can leave
    -- all of them to their defaults, because @WITH@ names at least one input.
  | WithalOnPlainAlternative
    -- ^ @T@ is an alternative of an enumeration that carries nothing.
  | WithalOverloaded
    -- ^ @T@ is one of several definitions of its name; @WITHAL@ names no field
    -- to choose between them.
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | The places where a @BUT WITH@ makes brackets compulsory
-- ('UpdateNeedsBrackets').
data UnbracketedAt
  = UpdateListInFieldValue
    -- ^ A @BUT WITH@ inside the value of a field, whose own list uses commas:
    -- a comma could be read as ending that list or as continuing it.
  | RecordListInUpdateValue
    -- ^ A record's @WITH@ list with commas, inside the value of a field of a
    -- @BUT WITH@: it takes what may have been meant as a further change, and
    -- nothing else would report that the change was lost.
  | UpdateAfterOf
    -- ^ A @BUT WITH@ written as an input after @OF@: it reads as if it changed
    -- what the call gives back, and changes only that input.
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

data CheckError =
    OutOfScopeError Name (Type' Resolved)
  | NameHasNoValueHere Name Resolved HeldBackWhy
    -- ^ A name read in a @HENCE@ that an action of the same spelling bound
    -- where the @HENCE@ runs without a value for it: the name as it is read,
    -- the name the action bound (for its range), and why the @HENCE@ has none
    -- ('HeldBackWhy'). An unknown identifier of its own kind: it has the code
    -- of 'OutOfScopeError', and none of an implicit input to an @\@export@.
  | ActionNameNotUnderHeading Name
    -- ^ A name with a heading before it, in an action, that nothing answers to.
    -- Of its own kind for the same reason: it is no input to an @\@export@, and
    -- the service does not deploy a file that has one.
  | KindError Kind [Type' Name]
  | TypeMismatch ExpectationContext (Type' Resolved) (Type' Resolved) -- expected, given
  | DefaultedInputMismatch Text Resolved ExpectationContext (Type' Resolved) (Type' Resolved)
    -- ^ A 'TypeMismatch' on an input of a rule that states no type for it,
    -- which the built-in operator named first settled ('OperatorInputs')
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
  | AmbiguousTermError Name [(Resolved, Type' Resolved)]
  | AmbiguousOperatorError Text
  | AmbiguousTypeError Name [(Resolved, Kind)]
  | InternalAmbiguityError
  | IncorrectArgsNumberApp Resolved Int Int [Text] [Text]
    -- ^ expected, given; then, when a call by position gives fewer inputs than
    -- the callee takes and the callee declares a @TYPICALLY@ default for some
    -- of them, the names of the inputs that have one and of those that do not,
    -- so the message can show the @WITH@ form that leaves the first to their
    -- defaults (both lists are empty otherwise).
  | IllegalApp Resolved (Type' Resolved) Int
  | IllegalAppNamed Resolved (Type' Resolved)
  | IncompleteAppNamed Resolved [OptionallyNamedType Resolved]
  | IncompleteWithal Resolved [(OptionallyNamedType Resolved, Bool)]
    -- ^ The fields that have no default, each with whether a @TYPICALLY@ could
    -- give it one ('L4.TypeCheck.fieldTakesLiteralDefault').
    -- ^ @T WITHAL@ (TYPICALLY-ONE-BEHAVIOUR-SPEC.md T1) on a record, some of
    -- whose fields declare no @TYPICALLY@: it names each of them.
  | IllegalWithal Resolved WithalMisuse
    -- ^ @T WITHAL@ where @T@ is not a record whose defaults it can take.
  | CheckInfo (Type' Resolved) (Maybe SrcRange)
  | CheckWarning CheckWarning
  | IllegalTypeInKindSignature (Type' Resolved)
  | MissingEntityInfo Resolved
  | RuleLeavesTypesOut Name Bool [Name]
    -- ^ A rule that says @IS A TYPE@ works for any type, and must write all its
    -- types (Open Rulings TYPES, options 5 and 4, ruled 2026-12-26). Carries
    -- the rule, whether its @GIVETH@ is left out, and the inputs written with
    -- no type.
  | UntypedRuleBoundToTypeVariable [(Resolved, Bool)] Resolved
    -- ^ A rule that leaves types out, used, directly or through another rule,
    -- in a rule that says @IS A TYPE@, had its type fixed to that rule's type
    -- variable, which exists nowhere else (Open Rulings TYPES, option 4).
    -- Carries the rules whose type names it, each with whether it is an
    -- @ASSUME@ of this module (which is asked for its type, not a @GIVETH@),
    -- and the type variable. It stands where 'MissingEntityInfo' did.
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
  | MisattachedSectionGiven Name (Maybe Name)
    -- ^ A column-1 @GIVEN@ that opens a section and declares a name the
    -- declaration it attaches to never uses. Carries the unused parameter name
    -- and the name of the section whose heading it sits under. See
    -- 'L4.Desugar.detectMisattachedSectionGivens'.
  | UnreadImplicitSupply Resolved Resolved
    -- ^ A @WITH@ site named a section binder that the callee does not read,
    -- directly or through anything it calls. Arguments: the callee, the binder.
    -- Under R1 a @WITH@ may name a binder /in the callee's read-set/; there is
    -- nowhere to put a value for one outside it, so the override would silently
    -- do nothing. See 'L4.Discharge.unreadImplicitSupplies'.
  | AmbiguousImplicitSupply Resolved Resolved
    -- ^ A @WITH@ site named a binder the callee reads under two or more
    -- same-spelled binders, and its own 'Unique' matched none of them, so there
    -- is no way to tell which was meant. Arguments: the callee, the supplied
    -- name. See 'L4.Discharge.ambiguousImplicitSupplies'.
  | MisdeliveredImplicitSupply Resolved Resolved Resolved
    -- ^ A @WITH@ site whose value was type-checked against one section binder
    -- and would be delivered to another of the same spelling, declared at a
    -- different type. Arguments: the callee, the binder checked against, the
    -- binder that receives. smucclaw\/l4-ide#960 — the two questions are
    -- answered in different scopes ('L4.TypeCheck.sectionBinderFor' abstains
    -- once a spelling has two binders; 'L4.Discharge.suppliesBinder' decides
    -- delivery from the callee's read-set), so nothing checks the value against
    -- the type it arrives at. See 'L4.Discharge.misdeliveredImplicitSupplies'.
  | AmbiguousRootBinders Resolved Name [Resolved]
    -- ^ A root — a directive, or an @\@export@ed definition — whose read-set
    -- holds two or more same-spelled section binders (R3). Whatever a supply
    -- at this root named, only one of them could receive it and the other
    -- would silently fall to its default, so the answer depends on which
    -- binder the resolver happened to pick. Arguments: the root (the
    -- exported definition's name, or the head of the directive's expression),
    -- the spelling they share, and the binders themselves, in declaration order
    -- and re-spelled under their declaring sections ('sectionQualifiedWith').
    -- See 'L4.Discharge.ambiguousRootBinders'.
  | RestatedSectionBinder Name
    -- ^ A function's own @GIVEN@ restates a name a section-level @GIVEN@
    -- already binds (R2). Carries the parameter name.
  | JsonDecodeAtTypeParameter Resolved (Type' Resolved) [Resolved]
    -- ^ A @JSONDECODE@ applied to its text whose type to decode into mentions
    -- a type parameter (a @GIVEN a IS A TYPE@), which has no value when the
    -- rules run, so nothing can guide the decode (smucclaw/l4-ide#1078,
    -- option C).
    -- Arguments: the @JSONDECODE@ itself, the type it would decode into, and
    -- the type parameters that type mentions. Not raised for a type that is
    -- only unsolved. See 'L4.TypeCheck.decodesAtTypeParameters'.
  | JsonDecodeWithoutType Resolved (Type' Resolved)
    -- ^ A @JSONDECODE@, applied to its text or handed on as a function, whose
    -- type to decode into nothing in the module fixes: the type it would
    -- decode into still holds an inference variable when the module has been
    -- checked (smucclaw/l4-ide#993; ruled by Meng 2026-12-29: an error in
    -- @l4 check@). Run, such a decode had nothing to go by and read the text
    -- untyped, so a JSON object came back as @NOTHING@ inside a @RIGHT@, with
    -- no message. Arguments: the @JSONDECODE@, and the type it was left with
    -- (the @EITHER STRING t@ an applied one gives, the function type of a bare
    -- one). Not raised for a type that mentions a type parameter, which
    -- 'JsonDecodeAtTypeParameter' and 'JsonDecodePassedAtTypeParameter'
    -- refuse. See 'L4.TypeCheck.decodesWithoutType'.
  | JsonDecodePassedAtTypeParameter Resolved (Type' Resolved) [Resolved] (Maybe (Resolved, Maybe SrcRange, Type' Resolved))
    -- ^ A bare @JSONDECODE@, handed on as a function, at a function type that
    -- mentions a type parameter (smucclaw/l4-ide#1078, option C extended to
    -- the bare reference; decided by Claude 2026-11-21, pending Meng's review).
    -- Arguments: the @JSONDECODE@, the function type it is handed on at, the
    -- type parameters that type mentions, and the innermost definition around
    -- it whose @GIVETH@ mentions one of them (its name, where that @GIVETH@
    -- is, and its type), which is where the message says to write the type.
  | ImplicitCrossesImport Resolved Name
    -- ^ An @\@export@ed definition reaches a definition in an IMPORTED module
    -- that takes section binders as implicit inputs. Arguments: the exported
    -- definition's name, and the imported definition. Discharge does not cross
    -- @IMPORT@, so the imported binder appears in no schema, cannot be
    -- supplied at the boundary, and cannot be reached by @l4 batch@'s source
    -- rewrite — the export would validate a row it provably cannot evaluate.
    -- Ruled in @IMPLICIT-PROPS-DESIGN.md@ §11.19; the defect record is OF-7.
    -- See 'L4.Export.validateExportImplicitImports'.
  | SuppliedComputedField Name
    -- ^ Tried to give a computed field a value, in a record constructor or in
    -- a @BUT WITH@ (RECORD-UPDATE-SPEC R4). Carries the field name.
  | UpdateHeadNotRecord (Type' Resolved)
    -- ^ @\<base\> BUT WITH …@ where the base's type is not a record type with
    -- exactly ONE constructor (RECORD-UPDATE-SPEC R4). Covers an enum value, a
    -- multi-arm sum, a function and a primitive alike: in every one of them
    -- there is no single set of fields to carry through. Carries the base's
    -- type.
  | UpdateHeadTypeUnknown (Type' Resolved)
    -- ^ @\<base\> BUT WITH …@ where the base's type is still an inference
    -- variable at the point of the check, so which constructor to rebuild is
    -- not yet known (RECORD-UPDATE-SPEC R3.2, the @InfVar@ fail-safe). Reject
    -- rather than guess: the convention is 'L4.TypeCheck.isPrimitiveType'\'s
    -- @InfVar{} -> False -- Unknown type, don't skip analysis@.
  | DuplicateNamedInput Name Bool
    -- ^ The same input (or, for a record, the same field: the 'Bool' is
    -- 'True' when the call builds a record or a constructor) written twice in
    -- one @WITH@. It is refused whichever of the two writes the callee's own
    -- input and whichever a section input: the program cannot know which of
    -- the two values was meant (decided by Claude 2026-12-30, pending Meng's
    -- review). A call to a rule's own input used to be refused as an unknown
    -- name, which says nothing about the cause, and a section input given
    -- twice was not refused at all (legalese\/l4-ide#1577).
  | LetOverSectionInput Name
    -- ^ A @LET@ that gives a section input's name a value of its own
    -- (IMPLICIT-PROPS-DESIGN section 11.13, ruling R9 of 2026-09-04: \"a @LET@
    -- shadowing a name in scope stays an error\"). It was refused only over a
    -- name of the same rule; over a section input it was accepted, hid the
    -- input from the @LET@'s own body and left the rules it calls reading the
    -- supplied one (legalese\/l4-ide#1587). The name is the @LET@'s.
  | LetOverFileDefinition Name
    -- ^ A @LET@ that gives a value of its own to the name of a rule or an
    -- @ASSUME@ that this file defines, in any section: the same ruling R9
    -- applied to the file's definitions (decided by Claude 2026-12-31, pending
    -- Meng's review). No @WITH@ can supply such a name, so the message offers
    -- another name for the @LET@. The name is the @LET@'s.
  | DuplicateUpdateField Name
    -- ^ The same field written twice in one @BUT WITH@ list. Construction gets
    -- this rejection for free from 'L4.TypeCheck.supplyAppNamed' consuming the
    -- declaration's parameter list as it matches; update does not call that
    -- machinery, so it makes the rejection itself (R3.1, obligation 2).
  | UpdateNeedsBrackets UnbracketedAt (Maybe SrcRange)
    -- ^ Something written without brackets that could be read two ways around
    -- a @BUT WITH@ (RECORD-UPDATE-SPEC R6), so the author is asked for them.
    -- Carries which of the places it is, and where the expression that needs
    -- the brackets is.
  | ExportAssumeArityInput Resolved Resolved Int
    -- ^ An @export-decorated DECIDE reads a module-level ASSUME whose /app
    -- form/ carries arguments — @ASSUME \`is authorised\` p IS A BOOLEAN@,
    -- usually under a @GIVEN p IS A Person@. Its declared type is @BOOLEAN@
    -- and not an arrow, so the export check ('L4.Export.checkExports') cannot
    -- see it, but at
    -- run time it is still a rule of one or more inputs: it cannot be
    -- supplied over JSON, and every request that reaches it dies on an
    -- assumed term. Ruled R-X4, 2026-09-07 — the gate is keyed on the
    -- assumed rule's ARITY, so both spellings of an assumed rule are
    -- refused, and refused at check time rather than at the first request.
    -- Arguments: exported-function name, the assumed rule's name, its total
    -- arity (app-form arguments plus any arrow spine in the declared type).
  | ExportAssumeUntyped Resolved Name UntypedAssumeSite
    -- ^ An @export-decorated DECIDE reads an ASSUME with no type written
    -- (neither @IS A@ on it nor a @GIVETH@ above it), itself, through the
    -- definitions it calls, or through an @IMPORT@. A request cannot supply
    -- it: nothing says what kind of value to send, and the type the checker
    -- infers from its uses is not published in its place
    -- (smucclaw\/l4-ide#1155). Arguments: exported-function name, the assumed
    -- name, and which file assumes it. See
    -- 'L4.Export.validateExportUntypedAssumes'.
  | ExportAssumeNameClash Resolved Resolved
    -- ^ An @export-decorated DECIDE has a GIVEN parameter spelled the same
    -- as a module-level ASSUME it (or a helper it reaches) reads. Both
    -- would be one JSON property, so a request could not supply them
    -- separately. Arguments: exported-function name, the clashing GIVEN.
  | ActionPatternReference Name Name
    -- ^ R5 of @specs\/todo\/PATTERN-REFERENCE-RULE-SPEC.md@: a bare name in an
    -- ARGUMENT slot of a regulative action was read as a reference (R1) to
    -- something that is not a lexical local — a same-module top-level, a
    -- section-level binder, an @ASSUME@d term, or an imported name. It is a
    -- notice and asks the drafter for nothing: severity 'SInfo'.
    --
    -- Its job is the one thing a marker-free design cannot otherwise make
    -- loud — a top-level name added LATER capturing what used to be a
    -- wildcard. Lexical locals do not draw it (that reading is unambiguous),
    -- nor do constructors, nor the action HEAD ('AtActionHead').
    --
    -- Arguments: the name as written in the pattern, and the referent's
    -- defining name (whose range is the definition site).
  | FractionalTraceStamp Rational (Maybe SrcRange)
    -- ^ The time stamp of one of a @#TRACE@'s events (@AT@ or @WAITUNTIL@) is
    -- a literal, or a percentage of one, that is not a whole number. A notice,
    -- never an error: the evaluator uses the stamp as written, and the notice
    -- is only to say what @l4 explore@ does with it, which is not to read it
    -- (from a @#TRACE@ it takes the contract and the start), and by default to
    -- try whole instants. The trace's own start is not noticed, because the
    -- explorer reads it as its clock. Severity 'SInfo'.
    --
    -- Arguments: the stamp, and where it is written.
  | ActionPatternNotComparable (Expr Resolved) (Type' Resolved)
    -- ^ An argument slot of a regulative action pins a value of a __function__
    -- type — @MUST apply g@ under @GIVEN g IS A FUNCTION FROM NUMBER TO
    -- NUMBER@, or the same thing written @EXACTLY g@. Matching an event
    -- against a pinned value is an equality test, and two functions cannot be
    -- compared, so no event could ever match: the run dies with \"trying to
    -- check equality on types that do not support it\" at the first @#TRACE@.
    --
    -- Refused at check time rather than at the first trace (review of
    -- 2026-09-16, spec §4 R7): the reading cannot be what the drafter meant,
    -- and the two corrections — pin something comparable, or spell the
    -- placeholder as a name nothing else uses — are the same two R7 already
    -- offers for a reference that does not fit its slot.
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
  | JoinWithoutEvery (Join Name)
    -- ^ An @ONCE …@ join line under a @PARTY@ subject. The join says when a
    -- cast's continuation fires, and a single party is not a cast. Carries
    -- the join for its source range. (EVERY-EACH-QUANTIFIER-SPEC R-Q1.)
  | EmptyBreachBy (Expr Name)
    -- ^ @BREACH BY@ given a list literal with nobody in it (@EMPTY@, or
    -- @LIST@ with no elements). A breach blames at least one party, and a
    -- literal is decidable here; a COMPUTED list that turns out empty is
    -- refused when the rule runs instead (R-T3, EVERY-EACH-QUANTIFIER-SPEC
    -- §6.1). Carries the expression for its source range.
  | BreachByListNeedsPartyType (Expr Name)
    -- ^ @BREACH BY@ given a LIST while the rule's party type is still an
    -- inference variable — a top-level @MEANS@ with no @GIVETH@, or the left
    -- operand of a @RAND@\/@ROR@ that has none. Whether the list names several
    -- parties or one list-valued party is decided by the party type
    -- ('checkBreachParty'), so it cannot be decided here; guessing the
    -- element reading pinned the party type and failed at the use site
    -- (EVERY-EACH-QUANTIFIER-SPEC §6.1.1, adversarial pass round 2,
    -- R2-TC-1). Carries the expression for its source range.
  | ContinuationWithoutJoin (Expr Name)
    -- ^ A @HENCE@ or @LEST@ directly under an @EVERY@ with no @ONCE@ line.
    -- The join is mandatory there (R-Q1, RULED 2026-09-07): a default would
    -- silently decide barrier-or-fork, and the barrier reading reverses what a
    -- single-party @MAY … HENCE@ means today. Carries the first continuation
    -- present, for its source range.
  | WhoseWithoutCast Name (Expr Name)
    -- ^ @WHOSE@ under a quantifier with no cast (@EVERY t IN xs WHOSE …@).
    -- The first word of each operand names a FIELD, and with no cast there is
    -- no constructor to take the fields from (§13.6, RULED 2026-09-21).
    -- Carries the member variable and the filter, for the range.
  | WhoseNotAField Name Name [Name]
    -- ^ The first word of a @WHOSE@ operand is not a field of the cast.
    -- Carries the word, the cast it was read against, and the cast's fields.
  | WhoseOperandNotBare (Expr Name)
    -- ^ A @WHOSE@ operand does not begin with a bare word at all (it starts
    -- with @NOT@, a call, a parenthesis). @WHO@ is the general form.
  | AnchorUnavailable EdgeWord (Anchor Name) AnchorRefusal
    -- ^ A lifecycle anchor (@WITHIN d OF THE JOIN@ \/ @THE DEADLINE@ \/
    -- @THE ARMING@, EVERY-EACH-QUANTIFIER-SPEC §5.1.1, R-Q7B; on an @AFTER@
    -- since 2026-09-16, §5.1.2) written where the position it names does
    -- not exist. Carries the edge's keyword (for the wording), the anchor
    -- for its source range and the reason (see 'AnchorRefusal').
  | ReadNormRefused ReadRefusal (Expr Name)
    -- ^ A norm-log read (NORM-LOG-SPEC N4b, built by Claude 2026-11-24,
    -- pending Meng's review) written where it has no answer, or whose pattern
    -- cannot be matched: see 'ReadRefusal'. Carries the read, for its range.
  | LifecycleUnavailable LifecyclePoint (Expr Name) AnchorRefusal
    -- ^ A lifecycle VALUE (@THE JOIN@ \/ @THE DEADLINE@ as an expression,
    -- §2.6 card B1, built 2026-10-24) written where the position it names
    -- does not exist: the same refusals as 'AnchorUnavailable', worded for
    -- a value rather than an @OF@. Carries the point, the expression for
    -- its source range, and the reason.
  | ArmingUnavailable (Expr Name)
    -- ^ @THE ARMING@ as a VALUE written where the machine never binds it
    -- (refusal 8 of EVERY-EACH-QUANTIFIER-SPEC §5.1.1.1; card B1c, RULED
    -- 2026-10-24): outside every deonton's own slots ('inOwnSlots') and
    -- outside every @HENCE@ or @LEST@ ('enclosingObligation') — at the top
    -- level, in a top-level rule's @WHERE@, in a function's body, in an
    -- @EVERY@'s @IN@ roll or @WHO@\/@WHOSE@ filter. Before B1c the module
    -- checked and the run refused it on every input. Carries the
    -- expression for its source range.
  | AnchorNotAnInstant EdgeWord (Expr Name) (Type' Resolved)
    -- ^ The expression after @OF@ in a @WITHIN@ or an @AFTER@ (R-Q7C) is
    -- neither a NUMBER (an instant on the trace's own clock) nor a DATE.
    -- Carries the edge's keyword, the expression, for its range, and the
    -- type it was found to have.
  | OpeningNotAnInstant (Expr Name) (Type' Resolved)
    -- ^ The expression after @AFTER@ (EVERY-EACH-QUANTIFIER-SPEC §5.1.2,
    -- R-X5) is neither a NUMBER (a duration) nor a DATE (the instant the
    -- window opens). Carries the expression, for its range, and its type.
  | LastDayNotADay (LastDay Name) (Type' Resolved)
    -- ^ the day of an @EXPIRES ON@ that is neither a DATE nor a NUMBER, or the
    -- length of an @EXPIRES AFTER@ that is neither a NUMBER nor a PERIOD
  | AbsoluteEdgeAnchored (Anchor Name)
    -- ^ @AFTER date OF anchor@: a DATE is already an instant, so it has
    -- nothing to count from. Carries the anchor, for its range.
  | EmptyWindow (Deadline Name) Rational Rational
    -- ^ @AFTER d1 WITHIN d2 OF anchor@ with both offsets literals and
    -- @d1 > d2@ from the same anchor: the window closes before it opens
    -- (§5.1.2.2, RULED 2026-09-16: the check applies only to the explicitly
    -- anchored form — bare @AFTER d1 WITHIN d2@ re-anchors and cannot be
    -- empty). Carries the closing edge, for its range, and the two offsets.
  | NegativeWindowOffset EdgeWord (Expr Resolved) Rational
    -- ^ A count written out as a negative number after @AFTER@ or @WITHIN@,
    -- either bare (@AFTER -3@) or as the one count of a period word of the
    -- periods library (@WITHIN -2 months@) (card A8, ruled 2026-09-21,
    -- EVERY-EACH-QUANTIFIER-SPEC §2.6; legalese/l4-ide#1573). Carries the edge,
    -- the written number, for its range, and its value. A negative count that
    -- is worked out is not a check error.
  | NonWholePeriodCount (Expr Resolved) Text Rational
    -- ^ A period of months or years of the periods library whose count is
    -- written out and is not a whole number (@WITHIN 1.5 months@) (card U5,
    -- option A, ruled 2026-12-02, DATE-LIBRARY-SPEC R-D3; legalese/l4-ide#1573).
    -- Carries the written number, for its range, the word, and its value. The
    -- same refusal for a count that is worked out is the library's, when the
    -- contract runs.
  | BeforeOnJoinLine (Deadline Name)
    -- ^ @BEFORE date@ on a join line (@ONCE … BEFORE@, @UPON EACH BEFORE@):
    -- not built there (2026-09-16); the act position takes it. Carries the
    -- edge, for its range.
  | RegulativeActorMismatch Resolved Resolved Resolved
    -- ^ A regulative @PARTY p MUST a@ (or a @PARTY p DOES a@ event) binds a
    -- party to an action belonging to a different actor. In a value-actor
    -- @DEONTIC PartyT ActionT@ contract, an action's actor is the field of its
    -- record whose value is a constructor of @PartyT@. Arguments: the
    -- obligated/acting party, the action's own actor, the action name.
  | TypicallyValueNotALiteral Name
    -- ^ The TYPICALLY default value must be a literal (a compile-time
    -- constant): a number or string literal, or a nullary constructor.
  | TypicallyRequiresType Name
    -- ^ A TYPICALLY default was written on a binder with no explicit type, so
    -- the default cannot be type-checked. Require an explicit type annotation.
  | TypicallyOnTypeVariable Name
    -- ^ A TYPICALLY default was written on a TYPE variable / type binder, where
    -- a default value is meaningless.
  | TypicallyOnComputedField Name
    -- ^ A TYPICALLY default was written on a computed field (one with a MEANS
    -- clause). The field is derived, so a default would never be used
    -- (TYPICALLY-ONE-BEHAVIOUR-SPEC.md T1). Carries the field.
  | TypicallyRemoved TypicallyRemovedInfo
    -- ^ A @TYPICALLY \<default\>@ clause, anywhere it can be written: on a
    -- rule's or a section's @GIVEN@, on a function's input, on a record field
    -- or an enum payload field, or on an @ASSUME@. The word has been removed
    -- from L4 (ruled by Meng 2026-12-26, Open Rulings card TYPICALLY, option
    -- A), and this says what to write instead, in four lines, and points at
    -- the manual page. The parser still reads the clause, so that the checker
    -- can say so and so that an old file gets an explanation and not a parse
    -- error; the tokens and the rule that keeps the explanation come with a
    -- later change.
    --
    -- One error for each clause, drawn where the clause is written
    -- ('L4.TypeCheck.reportTypicallyRemoved'). The check goes on as if the
    -- default had been kept, so that nothing after it is hidden. The code is
    -- @check/typically-removed@; it replaces the warning @lint/deprecated-typically@,
    -- whose code is retired.
  | WithalRemoved WithalRemovedInfo
    -- ^ A @T WITHAL@ expression, removed for the same reason; the code is
    -- @check/withal-removed@, which replaces @lint/deprecated-withal@.
  | MeansOnAlternativeField Name Name
    -- ^ A MEANS clause was written on a payload field of an enum constructor.
    -- Only a record's field can be computed: a constructor's payload is
    -- supplied when the constructor is applied, so the clause would never be
    -- evaluated (Lane C L7, ruled 2026-10-12). Carries the constructor
    -- and the field.
  | NonassertableOnNonDefinition Text (Maybe Text) (Maybe SrcRange)
    -- ^ An @\@nonassertable@ annotation sits above something that is not a
    -- definition: the first text says what (a declaration, an input, a section
    -- heading or its inputs, a directive, an import, a timezone), the second
    -- names it when it has a name. Only a named step can be closed to assertion.
    -- ^ An @\@nonassertable@ carried text after it that is not a comment.
    -- The mark takes no words: @\@nonassertable \`alpha\` MEANS TRUE@ would
    -- otherwise swallow the definition into the annotation and mark the next.
  | EndsBecauseOnNonDefinition Text (Maybe Text) (Maybe SrcRange)
    -- ^ An @\@ends-because@ annotation sits above something that is not a
    -- definition: the first text says what (a declaration, an assumption, an
    -- input, a section heading or its inputs, a directive, an import, a
    -- timezone), the second names it when it has a name. Only a definition can
    -- carry a reason for its recursion to end.
  | ImportUnderHeading Text (Maybe SrcRange) (Maybe SrcRange)
    -- ^ An @IMPORT@ stands below a @§@ heading. Imports are read only from the
    -- top of the file, before the first heading, so this one is not read: the
    -- module it names is not looked for and none of its names come in, and,
    -- until this error, nothing said so (smucclaw\/l4-ide#1136,
    -- legalese\/l4-ide#1437). Carries the module's name, the range of the
    -- @IMPORT@ and the range of the file's first heading. Decided by Claude
    -- 2026-12-26, pending Meng's review.
  | EndsBecauseNeedsReason (Maybe Text) (Maybe SrcRange)
    -- ^ An @\@ends-because@ with nothing after it, or only spaces. The text
    -- names the definition it is above, when there is one in sight. The reason
    -- is what a reader checks, so a mark without one is refused.
  | EndsBecauseNoted MarkNote
    -- ^ An @\@ends-because@ the checker accepted, its reason, and what it did
    -- (silenced a "could not check" ('CycleAlarm'), or not, and why): an
    -- information-level message, one per mark (recursion-limit ruling L4,
    -- 2026-11-20: "each use emits one information-level message carrying its
    -- reason"). Anchored on the mark. See 'L4.Cycles.cycleNotices'.
  | FixityAnnotationMalformed (Maybe SrcRange) Text
    -- ^ The payload of a fixity annotation ('@infixl' \/ '@infixr' \/
    -- '@infix') is not an integer between 1 and 9. Carries the annotation's
    -- source range and the raw payload text.
  | FixityConflict RawName [(Int, FixityDirection)]
    -- ^ At a use site, the binary operator has several fixity declarations in
    -- scope (e.g. via conflicting imports) that disagree. Carries the
    -- operator and the distinct conflicting fixities.
  | FixityReassociationClash (Maybe SrcRange) (RawName, Int, FixityDirection) (RawName, Int, FixityDirection)
    -- ^ An unparenthesized operator chain mixes operators of equal precedence
    -- whose associativity does not determine a grouping: mixed left/right
    -- associativity, or a non-associative ('@infix') operator chained at the
    -- same level. Carries the chain's range and both operators with their
    -- fixities.
  | OutsideMeaningNotTaken OutsideNote
    -- ^ Beside the errors of a module: at a name written with inputs after it,
    -- an input or local of no written type kept the name, although a meaning
    -- from outside the rule could have been applied there (legalese\/l4-ide#1567;
    -- decided by Claude 2026-12-31, pending Meng's review). A file that is
    -- refused for this has errors that say nothing about it, and some are
    -- reported at another line. Severity 'SInfo': it changes no verdict.
  | SuspiciousBinderPattern Resolved Resolved
  | SuspiciousClausePattern Name Bool Resolved Resolved
    -- ^ 'SuspiciousBinderPattern' for a pattern of a multi-clause group
    -- ('L4.TypeCheck.checkClauseMatrix'): a pattern that is a new name, close
    -- to a value of its input's type that no clause of the group matches.
    -- Arguments: the group's name, whether a GIVEN names its inputs, the new
    -- name, the value it resembles.
    -- ^ A CONSIDER branch pattern is a fresh binder (matching everything)
    -- whose name closely resembles a constructor of the scrutinee's type
    -- that no other branch covers — very likely a misspelled constructor.
    -- Severity 'SInfo': a hint, never blocking (legitimate catch-all names
    -- can trip the distance check). Arguments: the binder, the resembled
    -- constructor.
  | OpenedFieldCollisionAtRead OpenedFieldCollision
    -- ^ R5 (IMPLICIT-PROPS-DESIGN §11.7): a bare read of a field name that
    -- two or more record-typed binders of the same signature open. Anchored
    -- at the read; names every binder. See 'L4.Desugar.openFields'.
  | OpenedFieldCollisionAtOpening OpenedFieldCollision OpenedBinderDecl [Name]
    -- ^ The same collision, anchored at a binder after the first that opens
    -- the name: the "declaration that opens the second" of the ruling. The
    -- second argument is that binder; it is one of the collision's binders.
    -- The third is every field name these same binders collide on, so that
    -- two shared fields draw ONE error at the declaration rather than two
    -- stacked on the identical range.
    -- Emitted only alongside an 'OpenedFieldCollisionAtRead' — two binders
    -- that merely share a field name and read it as @r's f@ are fine.
  | OpenedFieldCaptured OpenedFieldCapture
    -- ^ A bare read of a field that an input opens, where the checker found
    -- something else for the input's name: a nearer @WHERE@ or @LET@ local, a
    -- lambda input, a pattern variable, a rule's input or a definition. The
    -- read is @r's f@, so the field of that thing would be read, with no word
    -- said (old smucclaw/l4-ide#982). Decided after the name is found
    -- ('L4.TypeCheck.checkOpenedRead'). Anchored at the read.
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | Why a clause of a multi-clause group is never tried.
data UnreachableClause
  = AfterClauseMatchingAnything Int
    -- ^ a clause above it matches every input; carries how many further
    -- clauses after this one are unreachable for the same reason
  | CoveredByClausesAbove
    -- ^ every input it matches is matched by a clause above it
  | AfterClauseBindingNewName [Name] Int
    -- ^ a clause above it matches every input because its patterns are
    -- new names (the first argument, as written), such as a misspelled
    -- value; carries how many further clauses are unreachable for the same
    -- reason
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

data CheckWarning
  = PatternMatchRedundant [Branch Resolved]
  | PatternMatchesMissing [BranchLhs Resolved] Bool
    -- ^ A CONSIDER does not cover all cases: the branches still needed. The
    -- 'Bool' says the list is only the first of more ('L4.TypeCheck.maxOverflowSuggestions'),
    -- and the warning then says so, and that adding them may not be enough: the
    -- check can go silent ('L4.TypeCheck.maxUncoveredNablas') with cases still missing.
  | PatternClausesMissing SrcRange Name Int [[Pattern Resolved]]
    -- ^ A multi-clause DECIDE\/MEANS pattern-matching group does not cover
    -- all cases ('L4.TypeCheck.checkClauseMatrix'). Carries the hull of the
    -- clause-head ranges (the warning anchor — never @\<no location\>@), the
    -- group's head name for display, how many clauses it has, and one row per missing clause: one
    -- pattern per argument column, wildcard columns pre-substituted with the
    -- column's GIVEN name so the renderer is dumb.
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
  | FixityIgnoredNonBinary RawName (Maybe SrcRange)
    -- ^ A fixity annotation was attached to a definition that is not a plain
    -- binary infix operator (pattern @_ op _@); the annotation is ignored.
    -- Carries the definition's name and the annotation's source range.
  | NlgOmitsNoInput Text (Maybe SrcRange)
    -- ^ A marker @%_name%@ in an @\@nlg@ sentence, which leaves an input out,
    -- names no input of the rule, so it prints as written
    -- (smucclaw\/l4-ide#1149; "L4.TypeCheck.Annotation"). Carries @name@ and
    -- the marker's range.
  | NowInGuard Text (Maybe SrcRange)
    -- ^ @NOW@ inside a @PROVIDED@ guard (NORM-LOG-SPEC N4, P2): it is the
    -- computer's wall clock when the program runs, not the time of the action
    -- the guard is checked against, which is @THE TIME OF THE ACTION@. @TODAY@ and
    -- @CURRENTTIME@ read the same clock and draw the same warning (decided
    -- by Claude 2026-11-24, pending Meng's review: N4 names only @NOW@).
    -- Carries the word and its source range. Only a warning: the wall clock
    -- is still the wall clock, and a rule may mean exactly that.
  | LifecycleNounHidesName LifecyclePoint (Maybe SrcRange) [Name] [Name]
    -- ^ @THE JOIN@, @THE DEADLINE@ or @THE ARMING@ written where the program
    -- has its own value spelled @JOIN@, @DEADLINE@ or @ARMING@ in scope
    -- ('L4.TypeCheck.checkLifecycle'). Since the nouns became values (§2.6
    -- card B1, 2026-10-24), @THE@ before one of them is always the lifecycle
    -- position: before, @WITH start IS THE DEADLINE@ passed the program's own
    -- @DEADLINE@ (the article was optional). Under a @HENCE@ that change is
    -- silent — a different number, no error — so this says so (B1a, ruled
    -- 2026-10-24). A warning in the editor and in @l4 check@, and a REFUSAL
    -- in jl4-service, which will not publish a module whose meaning moved
    -- silently. Dropping the @THE@ reaches the program's value; renaming it
    -- silences the warning, which is offered only when every such binding
    -- is defined in this module, since an importer may not own the module
    -- that defines the other. Carries the point, the range of the @THE …@
    -- written, and the program's bindings of that spelling: those defined
    -- in this module, then those imported.
  | OpenedFieldShadowsDefinition OpenedFieldShadow
    -- ^ R5 (IMPLICIT-PROPS-DESIGN §11.7): a bare read that an opened field
    -- won over a 0-ary constructor or top-level definition of the same name.
    -- The rank puts both below every opened field, and the ruling names
    -- neither, so this is the one place the rank decides an author's meaning
    -- silently. A warning, never an error: nothing that checked before this
    -- stops checking, and @r's f@ or a rename both silence it.
  | DeprecatedAssume DeprecatedAssumeInfo
    -- ^ An author-written @ASSUME@. The keyword is deprecated
    -- (IMPLICIT-PROPS-DESIGN.md §11.1), and this is the warning that says so
    -- — a warning, never an error, so nothing that checked before stops
    -- checking. Emitted once per declaration from 'L4.TypeCheck.inferAssume';
    -- the elaborations 'L4.Desugar.desugarSectionGivens' prepends for a
    -- section @GIVEN@ reach the same code and never draw it
    -- ('L4.Names.isSectionBinderElaboration').
  | CycleAlarm CycleWarning
    -- ^ smucclaw/l4-ide#1075: a rule whose HENCE or LEST leads back to
    -- itself, and that is not shown to come to an end ("could not check"),
    -- gives no time each time round ("no time"), or starts two or more
    -- copies of itself at once ("multiplies"); or an @\@ends-because@ above
    -- a rule the checker finds no way back to itself from. Rulings L3, L4 and the scope
    -- ruling (ii), recorded in @specs\/todo\/GLOBAL-DEPENDENCY-GRAPH-SPEC.md@; which
    -- finding draws which is 'L4.Cycles.cycleNotices'. Only on a module with
    -- no error: a module that does not check has no findings to trust.
  | SiblingLedgerRead SiblingRead
    -- ^ smucclaw/l4-ide#1069: two operands of a @RAND@, @ROR@ or
    -- @EVERY … UPON EACH@ can reach a read and a write of one ledger cell
    -- ('L4.Lint.SiblingReads'). A warning, as NORM-LOG-SPEC N10 requires of
    -- a static check: the run-time check is the refusal, and a
    -- writer-before-reader order is legitimate.
  | EndingRemark EndingNotice
    -- ^ what an @UNTIL@ or @EXPIRES@ drops, or does not do, that its reader may
    -- not expect ('L4.Lint.Endings')
  | SameRuleOnBothSides CopiesOfARule
    -- ^ legalese/l4-ide#1252: the same rule, with the same inputs, appears
    -- more than once in one chain of @RAND@s and makes a record
    -- ('L4.Lint.SiblingReads.copiesOfARule'). Each copy takes every event and
    -- makes its own record, so the ledger holds one for each: ruled by Meng
    -- 2026-12-24 (NORM-LOG-SPEC N19), a @RECALL ALL@ lists them all. A
    -- warning: two copies may be meant.
  | ListHoldsOnlyBullets (Maybe SrcRange) [Text]
    -- ^ @LIST@ with nothing after it but a block of @•@ bullets: the bullets
    -- are a list already, so the @LIST@ makes a list that holds that one list
    -- (legalese\/l4-ide#1603). The range is the @LIST@ expression, and the
    -- texts the bullets' items as the printer writes them, to show the
    -- bullets without it. A warning and not a refusal, because a list of one list
    -- is a list, and no answer changes (decided by Claude 2026-12-30, pending
    -- Meng's review; the plain list, without the warning, was the other
    -- reading and is Meng's to rule).
  | PercentReachChanged PercentReachChange
    -- ^ A @%@ written after the last input of a call: an application, or a
    -- call of a rule that starts with a word, at the top of a phrase or as an
    -- input of an infix call. With calls read from the rules in scope
    -- ('L4.TypeCheck.phraseOutcome'), a @%@ divides the item written just
    -- before it, so @inc 50%@ is @inc (50%)@; until this release it divided
    -- what the call gives, @(inc 50)%@. A transition warning, for one
    -- release, as 'L4.Parser.ResolveAnnotation.NotReachChanged' is for a
    -- tight @NOT@.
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
  | RenamedBuiltin SrcRange Text Text
    -- ^ A built-in written with its old spelling: the range written, the old
    -- spelling and the new one (@`WAIT UNTIL`@ is now @WAITUNTIL@). The old
    -- spelling still resolves to the same built-in, so nothing changes but
    -- the warning (Note [Renamed built-ins] in "L4.TypeCheck.Environment").
  | RenamedLifecycleNoun (Maybe SrcRange) Text Text
    -- ^ A lifecycle noun written with its old words: the range written, the
    -- old words and the new ones (@THE INSTANT@ is now @THE TIME OF THE
    -- ACTION@, ruled 2026-12-26, card STAMP). The old words still read as the
    -- same lifecycle point, so nothing changes but the warning, for one more
    -- prerelease ('L4.TypeCheck.checkLifecycle').
  | DatedTimeOfTheAction (Maybe SrcRange) Text Rational Bool
    -- ^ A guard compares THE TIME OF THE ACTION with a number below 365, in a
    -- rule that a @#TRACE@ starting on a date runs: the range of the
    -- comparison, the operator as written, the number, and whether the
    -- comparison holds on every date (so the other way, on none). On a dated
    -- trace the time of the action is a day number, 739981 for 1 January 2026,
    -- so the comparison never separates one date from another
    -- ('L4.TypeCheck.warnDatedTimeOfTheAction'; 365 is the day number of
    -- 1 January 0001, below which calendar.l4 refuses a day number as a date).
  | LestWithoutDeadline LestWithoutDeadlineInfo
    -- ^ smucclaw/l4-ide#1097: a @LEST@ that nothing can ever reach, because
    -- the rule's modal reaches its @LEST@ only when its deadline passes and
    -- the rule has no deadline ('L4.TypeCheck.warnLestWithoutDeadline').
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | Everything 'LestWithoutDeadline' needs to phrase its advice.
data LestWithoutDeadlineInfo = MkLestWithoutDeadlineInfo
  { range :: Maybe SrcRange
    -- ^ The @LEST@ keyword, the warning's anchor; the @LEST@'s body when the
    -- keyword cannot be found.
  , modal :: DeonticModal
    -- ^ @MUST@, @DO@ or @MAY@: never 'DMustNot', whose @LEST@ is reached by
    -- the forbidden act, deadline or not.
  , quantified :: Bool
    -- ^ An @EVERY@ rule, whose deadline may also go on its @ONCE@ or
    -- @UPON EACH@ line.
  , opens :: Bool
    -- ^ The rule has an @AFTER@: a window that opens and never closes.
  }
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | What a transition warning for a @%@ after a call says (see
-- 'PercentReachChanged'): the call, as written, both ways.
data PercentReachChange = MkPercentReachChange
  { range :: Maybe SrcRange
    -- ^ The call, from its first item to the @%@.
  , nowReads :: Text
    -- ^ How it reads: the last input and its @%@ in brackets, @inc (50%)@.
  , usedToRead :: Text
    -- ^ How it read until this release: the call in brackets, then the @%@,
    -- @(inc 50)%@.
  }
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | Everything 'TypicallyRemoved' needs to say which use it is.
data TypicallyRemovedInfo = MkTypicallyRemovedInfo
  { range :: Maybe SrcRange
    -- ^ The @TYPICALLY \<default\>@ text: from the keyword to the end of the
    -- default. The default alone when the keyword's own token is not there
    -- (a node the checker built, not one that was parsed).
  , name :: Name
    -- ^ The input or field the clause belongs to, as written.
  , owner :: Maybe Name
    -- ^ The record, or the enum constructor, that a field or payload field
    -- belongs to, or the rule that an input of a rule belongs to (read off the
    -- error context). 'Nothing' for a section input and a function's input.
  , site :: TypicallySite
  , value :: Text
    -- ^ The default, as printed.
  }
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | Where a @TYPICALLY@ clause was written, which decides what the advice
-- can tell the author to write instead.
data TypicallySite
  = TypicallyOnInput
    -- ^ On an input of a rule.
  | TypicallyOnSectionInput
    -- ^ On an input of a section's @GIVEN@.
  | TypicallyOnLambdaInput
    -- ^ On an input of a function written with @GIVEN … YIELD@.
  | TypicallyOnRecordField
  | TypicallyOnPayloadField
    -- ^ On a field of an enum constructor that carries data.
  | TypicallyOnAssume
    -- ^ On an @ASSUME@ the author wrote.
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | Everything 'WithalRemoved' needs to phrase its advice.
data WithalRemovedInfo = MkWithalRemovedInfo
  { range :: Maybe SrcRange
    -- ^ The @T WITHAL@ expression.
  , name :: Name
    -- ^ @T@, as written.
  }
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | Is this one of the two errors that say @TYPICALLY@ and @WITHAL@ have been removed?
-- The rules that check generated source drop exactly these
-- ('LSP.L4.Rules', the type-check rule).
isTypicallyRemoval :: CheckError -> Bool
isTypicallyRemoval = \ case
  TypicallyRemoved {} -> True
  WithalRemoved {}    -> True
  _                   -> False

-- | Whether an error is 'ImportUnderHeading'. A check run with
-- 'L4.EvaluateLazy.allowImportsUnderHeadings' leaves these errors out of its
-- result ('LSP.L4.Rules').
isImportUnderHeading :: CheckError -> Bool
isImportUnderHeading = \ case
  ImportUnderHeading {} -> True
  _                     -> False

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
-- conditional, and there are several ways for it to be withheld, not one.
data ExactlyAdvice
  = DropTheKeyword Text
    -- ^ The pasteable text that replaces @EXACTLY \<operand\>@: the bare name
    -- for a name operand, the parenthesised expression otherwise. Safe: a
    -- literal is already a literal in pattern position, a constructor is
    -- already a constructor pattern, and a reference is what @EXACTLY@ meant.
  | KeepItUnresolved
    -- ^ A bare-name operand that names nothing in scope, or only a field
    -- selector: R1 would read it as a fresh placeholder matching anything.
    -- Phase A measured one such site in the corpus,
    -- @jl4\/examples\/not-ok\/tc\/every-unbound-variable.l4:11@, and it is a
    -- fixture whose whole purpose is that error.
  | KeepItShadowedByConstructor Name
    -- ^ A bare-name operand that names __both__ a data constructor and a
    -- value. @EXACTLY n@ evaluates @n@ as an expression, which is the value;
    -- the bare name takes R1's first row, which is the constructor. Both
    -- readings type-check and they mean different things, so the drop would
    -- silently change the rule (the review of 2026-09-16 found the warning
    -- recommending exactly that edit). Carries the operand as written.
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

-- | Everything 'DeprecatedAssume' needs to phrase its advice.
data DeprecatedAssumeInfo = MkDeprecatedAssumeInfo
  { name :: Name
    -- ^ The declared name, restructured to the head keyword for a mixfix or
    -- infix pattern (@a `plus` b@ is named @plus@); the warning's anchor.
  , role :: AssumeRole
  , place :: AssumePlace
  , replacement :: Maybe Text
    -- ^ The pasteable line that replaces it (@GIVEN age IS A NUMBER@,
    -- @DECLARE Person@), when the shape lets one be spelled; a line with a
    -- @<type>@ hole when the type cannot be written down at the destination.
  , aliases :: [Name]
    -- ^ Names the @ASSUME@'s own @AKA@ gave it. A @GIVEN@ cannot carry an
    -- @AKA@, so the advice names them.
  , annotated :: Bool
    -- ^ A @\@desc@ or @\@ref@ was written above the @ASSUME@; it moves with it.
  , hasTypically :: Bool
    -- ^ The @ASSUME@ carries a @TYPICALLY@, which has an error of its own
    -- ('TypicallyRemoved'): the message must not say that nothing is broken.
  }
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | Which of @ASSUME@'s jobs a declaration was doing, read off its checked
-- signature alone — no use-site analysis — so 'DeprecatedAssume' can name the
-- spelling that replaces it. The one job this cannot see is a term-shaped
-- refusal (@ASSUME `no figure exists before commencement` IS A NUMBER@),
-- which is why the term-role message names @REFUSE@ as well.
data AssumeRole
  = AssumeTypeRole
    -- ^ @ASSUME T IS A TYPE@ (or @GIVETH A TYPE@ above a bare @ASSUME T@): a
    -- bodiless @DECLARE T@, the opaque type of §11.1.1.
  | AssumeAnyTypeRole
    -- ^ No inputs, and the result type is one of the declaration's own type
    -- variables (@GIVEN a IS A TYPE@ then @ASSUME gap IS AN a@): nothing can
    -- ever supply a value, so the only replacement is a @REFUSE@. A
    -- /function/ over its own type variables (@ASSUME identity x IS AN a@) is
    -- suppliable and is a term.
  | AssumeUntypedRole
    -- ^ No result type was written at all (@ASSUME w@ with neither @IS A@
    -- nor @GIVETH@). The checker may still infer one from the uses, but the
    -- author has to write it at the destination.
  | AssumeTermRole
    -- ^ A value or a function the boundary supplies: a section @GIVEN@.
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | Where the @ASSUME@ was written. A @WHERE@-local one has no section to
-- move to; its destination is the enclosing rule's own @GIVEN@.
data AssumePlace = AtTopLevel | InWhere
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | Where an @ASSUME@ with no type, which an @\@export@ reads, is written, and
-- whether it takes inputs. It changes what the author can do about it: a
-- request can supply an @ASSUME@ of the exporting file once it has a type, but
-- not one of an imported file, with a type or without, and not a rule with
-- inputs of its own anywhere.
data UntypedAssumeSite
  = AssumedInThisFile
  | AssumedInImportedFile
  | AssumedRuleInImportedFile
    -- ^ In an imported file, and with inputs on its head: a rule, which can
    -- never be an input of the export, so a type is no help.
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | An @ASSUME@ with no type written, as an importer needs to know it.
data UntypedAssume = MkUntypedAssume
  { name :: Name
  , takesInputs :: Bool
    -- ^ Inputs on its head (@ASSUME f x@), which make it a rule.
  }
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | For each name that reads an @ASSUME@ with no type written (the assumed
-- name itself, and every definition that reaches it), those assumed names,
-- keyed by 'Unique' so that each is listed once. Carried across the import
-- boundary for 'L4.Export.validateExportUntypedAssumes', because an importer
-- cannot see in the 'EntityInfo' whether a type was written: it holds the one
-- the checker inferred.
type UntypedAssumeReaders = Map Unique (Map Unique UntypedAssume)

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
  | ExpectDatedTraceStampContext -- a time written in the events of a #TRACE that starts at a DATE (Time Units U4)
  | ExpectRegulativeFollowupContext -- hence clause of regulative rule
  | ExpectEndedPartContext -- the part under an UNTIL or EXPIRES
  | ExpectRegulativeContractContext -- when invoking a contract directive
  | ExpectRegulativeEventContext -- check an event expr
  | ExpectRegulativeProvidedContext -- the provided clauses are predicates on the variables bound by the pattern
  | ExpectPartyActionAgreementContext -- a PARTY may only be obligated to perform its own (actor-indexed) actions
  | ExpectAssertContext -- assertions should be Boolean
  | ExpectPostUrlContext -- URL argument of POST
  | ExpectPostHeadersContext -- headers argument of POST
  | ExpectPostBodyContext -- body argument of POST
  | ExpectConcatArgumentContext -- argument of CONCAT
  | ExpectAsStringArgumentContext -- argument of AS STRING
  | ExpectTypicallyValueContext Name -- TYPICALLY value must match the declared type
  | ExpectBreachReasonContext -- reason argument of BREACH
  | ExpectBreachPartyContext -- the BY argument of BREACH: a party, or a LIST of parties
  | ExpectRefuseMessageContext -- message argument of REFUSE
  | ExpectRecordCellContext -- cell (path) argument of RECORD/COMMIT/ATTEST
  | ExpectQuantifierCastContext -- the constructor after EVERY must build values of the party type
  | ExpectQuantifierFilterContext -- the WHO clause of an EVERY is a predicate on the bound variable
  | ExpectQuantifierRollContext -- the IN clause of an EVERY is the LIST the cast is drawn from
  | ExpectJoinDeadlineContext -- a join line's WITHIN bounds the joined state
  | ExpectAnchoredDurationContext -- the duration of an anchored WITHIN: everything before OF, where OF is not application
  | ExpectBeforeInstantContext -- the instant after BEFORE, the window's absolute closing edge: a DATE (a duration is WITHIN's)
  | ExpectUpdateBaseContext -- the base of a BUT WITH must be a value of the record type being rebuilt
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | Which edge of the window an anchor or an instant was written on, for
-- the wording of a diagnostic: @WITHIN@ (the closing edge, R-Q7) or @AFTER@
-- (the opening edge, R-X5, 2026-09-16). The @WITHIN@ wordings are the ones
-- of 2026-09-15, byte for byte; the @AFTER@ ones substitute the word.
data EdgeWord = EdgeWithin | EdgeAfter
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | The keyword an 'EdgeWord' stands for.
edgeWordText :: EdgeWord -> Text
edgeWordText = \ case
  EdgeWithin -> "WITHIN"
  EdgeAfter  -> "AFTER"

-- | Why a lifecycle anchor was refused ('AnchorUnavailable'). Each names a
-- position in the life of the ENCLOSING obligation — the one whose @HENCE@
-- or @LEST@ the anchored obligation is the continuation of — and each reason
-- is a way for that position not to exist. Build decisions of 2026-09-15,
-- recorded in spec §5.1.1 and open to review there.
data AnchorRefusal
  = NoEnclosingObligation
    -- ^ @THE JOIN@ or @THE DEADLINE@ on an obligation that is not inside any
    -- @HENCE@ or @LEST@: there is nothing whose join or deadline it could be.
    -- (@THE ARMING@ is allowed there: it is the obligation's own arming,
    -- which is the default.)
  | OnJoinLine
    -- ^ @THE JOIN@ or @THE DEADLINE@ on a join line's own @WITHIN@: that
    -- @WITHIN@ IS the group's deadline, and its join has not fired when it
    -- is read. Only @THE ARMING@ (the EVERY's own arming) and an expression
    -- make sense there.
  | InstantOutsideGuard
    -- ^ @THE TIME OF THE ACTION@ written where no @PROVIDED@ guard is being checked: the
    -- contract clock it names is the stamp of the event a guard is matched
    -- against, and there is none at the top level, in a @WHERE@, in a
    -- continuation or in the body of a function (NORM-LOG-SPEC N4, P2)
  | JoinUnderLest
    -- ^ @THE JOIN@ under @LEST@: the join did not fire, so there is no
    -- instant to count from. The conservative reading of §5.1.1's open
    -- question; a build decision, not a ruling.
  | EnclosingHasNoDeadline
    -- ^ @THE DEADLINE@ where the enclosing obligation has no @WITHIN@ at
    -- all, on its act or on its join line.
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | Why a norm-log read is refused at check time (NORM-LOG-SPEC N4b; build
-- decisions of Claude 2026-11-24, pending Meng's review).
data ReadRefusal
  = ReadNoInstant
    -- ^ written outside a @PROVIDED@ guard with no @AS OF@: a read is true or
    -- false as at an instant, and only a guard has the event's own
  | ReadWordNotForModal ReadWord DeonticModal
    -- ^ a phrase that cannot fit the kind of rule it asks about (@EVER FAILED@
    -- about a @SHANT@): it would be "no" for every trace, so it names the
    -- words that fit (STATES card, condition 2)
  | ReadArity RawName Int Int
    -- ^ the action's constructor, how many fields it has, how many @_@ were
    -- written for them
  | ReadMatchesNoSite RawName
    -- ^ the action's constructor, declared in this module, with the written
    -- modal: no norm of the module has this modal and this constructor, so
    -- the read could never match anything and its answer would be "no" for
    -- every trace (NORM-LOG-SPEC N4b, condition 2)
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | Which continuation slot of an obligation a deonton sits in, for the
-- anchored @WITHIN@ (R-Q7B): a lifecycle anchor names a position in the
-- life of the ENCLOSING obligation, and two of them exist only in one slot.
data ContinuationSlot = InHence | InLest
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | What the checker knows about the obligation enclosing the one it is
-- checking: the slot it is in, whether the enclosing obligation has a
-- deadline to name (an act @WITHIN@\/@BEFORE@ or a join-line @WITHIN@),
-- and its modal. @Nothing@ in 'CheckEnv' means the top level. Set with
-- 'local' around a @HENCE@ or @LEST@ body ('L4.TypeCheck.checkDeontonBody'),
-- so a nested obligation — however deep inside a @LET@, @IF@ or @AND@ — sees
-- its nearest enclosing one, which is also what the machine binds at run
-- time.
--
-- The modal is there for the empty-window check ('L4.TypeCheck.checkWindowNotEmpty',
-- adversarial pass of 2026-09-16): under @LEST@ a bare @AFTER@ counts from
-- the failure time, which is the missed deadline for a @MUST@\/@DO@\/@MAY@
-- and the violating event's stamp for a @SHANT@ (spec §5.2) — so whether a
-- bare @AFTER@ shares @THE DEADLINE@ as its origin depends on what failed.
--
-- 'direct' says whether the deonton being checked is the continuation
-- ITSELF — written in the slot, or reached from it through an @IF@, a
-- @CONSIDER@, a @RAND@ — as opposed to a VALUE: an argument to a function,
-- or a @WHERE@\/@LET@ local, which the machine may attach to some other
-- obligation altogether (the lifecycle is bound at hand-off, dynamically;
-- 'L4.EvaluateLazy.Machine.bindLifecycle'). The slot and the modal are then
-- where the deonton was WRITTEN, not where it will run, so the empty-window
-- check compares a bare @AFTER@ against nothing but @THE ARMING@ there
-- (adversarial pass of 2026-09-16, round 2, R2-1: a literal window written
-- under a @MUST@'s @LEST@ but handed into a @SHANT@'s was refused although
-- the machine runs it open). The anchor refusals ('L4.TypeCheck.checkAnchor')
-- do not read it: they are the conservative syntactic reading §5.1.1 ruled.
data EnclosingObligation =
  MkEnclosingObligation
    { slot        :: !ContinuationSlot
    , hasDeadline :: !Bool
    , modal       :: !DeonticModal
    , direct      :: !Bool
    }
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | Why a name that an action's pattern binds has no value in a follow-up
-- ('CheckEnv.heldBackBinders'). The two places a follow-up runs without the
-- act having been done by one party: a @HENCE@ of a @SHANT@ runs when nobody
-- did the act, and the @HENCE@ of a group's @ONCE ALL HAVE@ runs once for the
-- whole group, each member of which bound a name of its own.
data HeldBackWhy
  = HeldBackKept
    -- ^ the @HENCE@ of a prohibition that was kept
  | HeldBackGroup
    -- ^ the @HENCE@ of a group that joins at @ONCE ALL HAVE@
  | HeldBackEndings
    -- ^ what follows an @UNTIL@ that names more than one act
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
    CheckInfo {}               -> SInfo
    -- a time on an ending line can be what was meant, and nothing would silence it
    CheckWarning (EndingRemark WindowOnPower {}) -> SInfo
    -- a ban that ends with its part can be what was meant, and the checker cannot tell
    CheckWarning (EndingRemark BanEndsWithTerm {}) -> SInfo
    CheckWarning {}            -> SWarn
    OutsideMeaningNotTaken {}  -> SInfo
    SuspiciousBinderPattern {} -> SInfo
    SuspiciousClausePattern {} -> SInfo
    ActionPatternReference {}  -> SInfo
    EndsBecauseNoted {}        -> SInfo
    FractionalTraceStamp {}    -> SInfo
    _                          -> SError

-- | The answers to @#CHECK@ directives among a module's diagnostics.
-- A @#CHECK@ is answered with a 'CheckInfo'. The other diagnostics that do not
-- block a check ('SWarn' and the other 'SInfo's, such as a @CONSIDER@ that
-- misses a case) answer no directive, so whatever lists @#CHECK@ results, the
-- editor's Inspector panel and its directive listing among them, must leave
-- them out.
checkDirectiveResults :: [CheckErrorWithContext] -> [CheckErrorWithContext]
checkDirectiveResults = filter isCheckResult
  where
    isCheckResult (MkCheckErrorWithContext CheckInfo {} _) = True
    isCheckResult _                                        = False

-- | Does this diagnostic refuse an @\@export@ for a reason that belongs to the
-- __JSON publication boundary alone__?
--
-- It says: a request carries values, and one of this export's inputs is a
-- /rule/, so no request can ever supply it. 'ExportAssumeArityInput' catches
-- the app-form spelling (@GIVEN p IS A Person@ / @ASSUME f p IS A BOOLEAN@) —
-- R-X4, 2026-09-07. The arrow spelling
-- (@ASSUME f IS A FUNCTION FROM Person TO BOOLEAN@) and an @EVENT@, which
-- were checker diagnostics here too, are refused since legalese/l4-ide#779
-- by the export check ('L4.Export.checkExports'), a pass of its own and not
-- a checker diagnostic, so they need no exception here.
--
-- __Why anything would want to skip them.__ @\@export@ carries two meanings at
-- once. To @l4 batch@, @l4 export@ and @jl4-service@ it means "publish this as
-- a web API", and there the refusal is exactly right. To the relational middle
-- end and the Blawx bridge it means only "this is the root to lower from", and
-- those emit a logic program, not a web API: an assumed predicate is a
-- perfectly good ASP input — it becomes an @#abducible@ the interview asks the
-- user about — so a refusal about JSON has no bearing on them. Teaching the
-- JSON side to carry a predicate as an enumerated row of values is backlog B
-- of the same ruling; until it lands, the two legs part company here.
--
-- __This is a permission to lower, never a permission to publish.__ Every path
-- that serves a request — @l4 check@ included — must keep treating these as
-- the 'SError's they are. Callers that skip them say so at the call site.
isExportPublicationRefusal :: CheckError -> Bool
isExportPublicationRefusal = \ case
  ExportAssumeArityInput {}   -> True
  _                           -> False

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
  NameHasNoValueHere {}          -> "check/unknown-identifier"
  ActionNameNotUnderHeading {}   -> "check/unknown-identifier"
  KindError {}                   -> "check/wrong-type-argument-count"
  TypeMismatch {}                -> "check/type-mismatch"
  DefaultedInputMismatch {}      -> "check/type-mismatch"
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
  RuleLeavesTypesOut {}          -> "check/rule-types-left-out"
  UntypedRuleBoundToTypeVariable {} -> "check/untyped-rule-bound-to-type-variable"
  DesugarAnnoRewritingError {}   -> "check/internal-error"
  AmbiguousPhrase {}             -> "check/ambiguous-phrase"
  UnreadablePhrase {}            -> "check/unreadable-phrase"
  CyclicComputedFields {}        -> "check/cyclic-computed-fields"
  CyclicTypeSynonyms {}          -> "check/cyclic-type-synonyms"
  SynonymExpansionLimit {}       -> "check/type-synonym-chain-too-long"
  SuppliedComputedField {}       -> "check/supplied-computed-field"
  -- record update (codes decided by Claude 2026-12-10, pending Meng's review)
  UpdateHeadNotRecord {}         -> "check/update-base-not-record"
  UpdateHeadTypeUnknown {}       -> "check/update-base-type-unknown"
  DuplicateUpdateField {}        -> "check/duplicate-update-field"
  -- decided by Claude 2026-12-30, pending Meng's review
  DuplicateNamedInput {}         -> "check/duplicate-named-input"
  LetOverSectionInput {}         -> "check/let-over-section-input"
  LetOverFileDefinition {}       -> "check/let-over-file-definition"
  UpdateNeedsBrackets {}         -> "check/update-needs-brackets"
  -- unstable-only constructors (2026-11 sync; codes assumed, not ruled)
  MisattachedSectionGiven {}      -> "check/misattached-section-given"
  UnreadImplicitSupply {}         -> "check/unread-implicit-supply"
  AmbiguousImplicitSupply {}      -> "check/ambiguous-implicit-supply"
  MisdeliveredImplicitSupply {}   -> "check/misdelivered-implicit-supply"
  AmbiguousRootBinders {}         -> "check/ambiguous-root-binders"
  RestatedSectionBinder {}        -> "check/restated-section-binder"
  ImplicitCrossesImport {}        -> "check/implicit-crosses-import"
  ExportAssumeArityInput {}       -> "check/export-assume-arity-input"
  ExportAssumeUntyped {}          -> "check/export-assume-untyped-input"
  ExportAssumeNameClash {}        -> "check/export-assume-name-clash"
  ActionPatternReference {}       -> "lint/action-pattern-reference"
  FractionalTraceStamp {}         -> "lint/fractional-trace-stamp"
  ActionPatternNotComparable {}   -> "check/action-pattern-not-comparable"
  ActionPatternNotComparableSlot {} -> "check/action-pattern-not-comparable"
  ActionPatternNotComparableHolds {} -> "check/action-pattern-not-comparable"
  ActionPatternNotComparableNames {} -> "check/action-pattern-not-comparable"
  JoinWithoutEvery {}             -> "check/join-without-every"
  EmptyBreachBy {}                -> "check/empty-breach-by"
  BreachByListNeedsPartyType {}   -> "check/breach-by-list-needs-party-type"
  ContinuationWithoutJoin {}      -> "check/continuation-without-join"
  WhoseWithoutCast {}             -> "check/whose-without-cast"
  WhoseNotAField {}               -> "check/whose-not-a-field"
  WhoseOperandNotBare {}          -> "check/whose-operand-not-bare"
  AnchorUnavailable {}            -> "check/anchor-unavailable"
  LifecycleUnavailable {}         -> "check/lifecycle-unavailable"
  ReadNormRefused {}              -> "check/read-refused"
  ArmingUnavailable {}            -> "check/arming-unavailable"
  AnchorNotAnInstant {}           -> "check/anchor-not-an-instant"
  OpeningNotAnInstant {}          -> "check/opening-not-an-instant"
  LastDayNotADay {}               -> "check/last-day-not-a-day"
  AbsoluteEdgeAnchored {}         -> "check/absolute-edge-anchored"
  EmptyWindow {}                  -> "check/empty-window"
  NegativeWindowOffset {}         -> "check/negative-window-offset"
  NonWholePeriodCount {}          -> "check/period-count-not-whole"
  BeforeOnJoinLine {}             -> "check/before-on-join-line"
  RegulativeActorMismatch {}      -> "check/regulative-actor-mismatch"
  TypicallyValueNotALiteral {}    -> "check/typically-value-not-a-literal"
  TypicallyRequiresType {}        -> "check/typically-requires-type"
  TypicallyOnTypeVariable {}      -> "check/typically-on-type-variable"
  TypicallyRemoved {}             -> "check/typically-removed"
  WithalRemoved {}                -> "check/withal-removed"
  NonassertableOnNonDefinition {} -> "check/nonassertable-on-non-definition"
  FixityAnnotationMalformed {}    -> "check/fixity-annotation-malformed"
  FixityConflict {}               -> "check/fixity-conflict"
  FixityReassociationClash {}     -> "check/fixity-reassociation-clash"
  -- legalese/l4-ide#1567 (code decided by Claude 2026-12-31, pending Meng's review)
  OutsideMeaningNotTaken {}       -> "check/outside-meaning-not-taken"
  SuspiciousBinderPattern {}      -> "lint/suspicious-binder-pattern"
  SuspiciousClausePattern {}      -> "lint/suspicious-clause-pattern"
  OpenedFieldCollisionAtRead {}   -> "check/opened-field-collision-at-read"
  OpenedFieldCollisionAtOpening {}-> "check/opened-field-collision-at-opening"
  OpenedFieldCaptured {}          -> "check/opened-field-captured"
  -- TYPICALLY wave (codes decided by Claude 2026-11-23, pending Meng's review)
  IncompleteWithal {}                -> "check/withal-fields-without-default"
  IllegalWithal {}                   -> "check/withal-misused"
  TypicallyOnComputedField {}        -> "check/typically-on-computed-field"
  MeansOnAlternativeField {}         -> "check/means-on-alternative-field"
  -- codes decided by Claude 2026-11-22, pending Meng's review
  EndsBecauseOnNonDefinition {}   -> "check/ends-because-on-non-definition"
  EndsBecauseNeedsReason {}       -> "check/ends-because-needs-reason"
  EndsBecauseNoted {}             -> "lint/ends-because-noted"
  -- legalese/l4-ide#1437 (code decided by Claude 2026-12-26, pending Meng's review)
  ImportUnderHeading {}           -> "import/under-heading"
  -- smucclaw/l4-ide#1078 (codes decided by Claude 2026-11-22, pending Meng's review)
  JsonDecodeAtTypeParameter {}       -> "check/jsondecode-at-type-parameter"
  JsonDecodePassedAtTypeParameter {} -> "check/jsondecode-passed-at-type-parameter"
  -- smucclaw/l4-ide#993 (ruled by Meng 2026-12-29)
  JsonDecodeWithoutType {}           -> "check/jsondecode-no-type"

-- | The code of a checker warning. See 'checkErrorCode'.
checkWarningCode :: CheckWarning -> Text
checkWarningCode = \ case
  PatternMatchRedundant {}    -> "lint/redundant-branch"
  PatternMatchesMissing {}    -> "lint/non-exhaustive-match"
  PatternClausesMissing {}    -> "lint/non-exhaustive-clauses"
  PatternClauseUnreachable {} -> "lint/unreachable-clause"
  ClauseAnnotationUnused {}   -> "lint/misplaced-clause-annotation"
  ClauseArityChanged {}       -> "lint/clause-arity-changed"
  -- unstable-only constructors (2026-11 sync; codes assumed, not ruled)
  FixityIgnoredNonBinary {}       -> "lint/fixity-ignored-non-binary"
  LifecycleNounHidesName {}       -> "lint/lifecycle-noun-hides-name"
  NowInGuard {}                   -> "lint/now-in-provided"
  -- smucclaw/l4-ide#1149 (code decided by Claude 2026-12-16, pending Meng's review)
  NlgOmitsNoInput {}              -> "lint/nlg-omits-no-input"
  OpenedFieldShadowsDefinition {} -> "lint/opened-field-shadows-definition"
  DeprecatedAssume {}             -> "lint/deprecated-assume"
  SiblingLedgerRead {}            -> "lint/sibling-ledger-read"
  SameRuleOnBothSides {}          -> "lint/same-rule-on-both-sides"
  EndingRemark n                  -> case n of
    PerformanceUnpaid {} -> "lint/ending-drops-a-duty"
    InstalmentDropped {} -> "lint/ending-drops-an-instalment"
    FollowsDropped {}    -> "lint/ending-drops-what-follows"
    WindowOnPower {}     -> "lint/time-on-an-ending-line"
    BanForbidsEnding {}  -> "lint/ending-act-is-forbidden"
    EndsAtAnything {}    -> "lint/ending-names-no-act"
    ExitByRor {}         -> "lint/exit-by-ror"
    -- legalese/l4-ide#1469 (code decided by Claude 2026-12-27, pending Meng's review)
    RoundKeptByLest {}   -> "lint/ending-keeps-the-next-round"
    DutyAfterLastDay {}  -> "lint/duty-after-the-last-day"
    BanEndsWithTerm {}   -> "lint/ban-ends-with-the-term"
  DeprecatedExactly {}            -> "lint/deprecated-exactly"
  PercentReachChanged {}          -> "lint/percent-reach-changed"
  -- decided by Claude 2026-12-30, pending Meng's review (legalese/l4-ide#1603)
  ListHoldsOnlyBullets {}         -> "lint/list-of-bullets"
  RenamedBuiltin {}               -> "lint/renamed-builtin"
  RenamedLifecycleNoun {}         -> "lint/renamed-lifecycle-noun"
  DatedTimeOfTheAction {}         -> "lint/dated-time-of-the-action"
  -- codes decided by Claude 2026-11-22, pending Meng's review
  CycleAlarm w                    -> cycleTroubleCode w.trouble
  -- smucclaw/l4-ide#1097 (code decided by Claude 2026-11-25, pending Meng's review)
  LestWithoutDeadline {}          -> "lint/lest-without-deadline"

-- | The code of each warning about a rule that starts itself again
-- (smucclaw/l4-ide#1075; "L4.Cycles.Warning"). One code for each warning,
-- so that a tool can tell the one an @\@ends-because@ silences from the two
-- it never does. No wildcard, as in 'checkErrorCode' (codes decided by
-- Claude 2026-11-22, pending Meng's review).
cycleTroubleCode :: CycleTrouble -> Text
cycleTroubleCode = \ case
  CouldNotCheckThat {} -> "lint/not-shown-to-end"
  GivesNoTime {}       -> "lint/starts-again-with-no-time"
  StartsCopies {}      -> "lint/starts-copies-at-once"
  StartsBesideOpen {}  -> "lint/starts-again-beside-open-sides"
  NothingToExplain     -> "lint/ends-because-off-cycle"

-- | Is this candidate still viable? Only 'SError'-severity diagnostics fail
-- a candidate. Warnings and hints attached along the way must NOT influence
-- name resolution: with a purely structural test (any diagnostic = failure),
-- a mere exhaustiveness warning inside one branch of a type-directed
-- disambiguation knocks out the correct candidate and resolution collapses
-- into spurious ambiguity or out-of-scope errors — and silencing the warning
-- (e.g. via @nonexhaustive) would change what a name resolves to.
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

-- | Bind an unbound inference variable, and record that it was bound
-- ('CheckState.bindLog'). The only way to bind one.
bindInfVar :: Int -> Type' Resolved -> Check ()
bindInfVar i t =
  modifying' #substitution (Map.insert i t)
    >> modifying' #bindLog (i :)
    >> modifying' #bindLogLen (+ 1)

-- | The state a counting combinator ('prune', 'softprune',
-- 'forkWithLazyFallback') runs its computation from: the state it was
-- entered with, without 'CheckState.plural'. A combinator counts the viable
-- outcomes OF ITS OWN SEARCH. A flag it was entered with says that the path
-- around it stands for two, which the consumer that made the merge counts;
-- read here, it counted that path again, once per combinator on the way,
-- and a search with one viable outcome inside a plural path (a @WHERE@
-- constant's own 'prune', in an operand after a merged one) was read as an
-- ambiguity, which killed the path, and the module took the meaning that was
-- left. (main 61c16b618, the soundness fix to legalese/l4-ide#683.)
fromEntry :: CheckState -> CheckState
fromEntry s = s { plural = False }

-- | Put back on every outcome of a counting combinator the flag it was
-- entered with ('fromEntry'), neither doubled nor cleared: an outcome of a
-- path that stands for two still stands for two.
backToEntry :: CheckState -> [(With CheckErrorWithContext a, CheckState)] -> [(With CheckErrorWithContext a, CheckState)]
backToEntry s0
  | s0.plural = map (\ (w, st) -> (w, st { plural = True }))
  | otherwise = id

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
  rangeOf (OutOfScopeError n _)             = rangeOf n
  rangeOf (NameHasNoValueHere n _ _)        = rangeOf n
  rangeOf (ActionNameNotUnderHeading n)     = rangeOf n
  rangeOf (TypicallyOnComputedField n)      = rangeOf n
  rangeOf (RuleLeavesTypesOut n _ _)        = rangeOf n
  rangeOf (MeansOnAlternativeField _ n)     = rangeOf n
  rangeOf (InconsistentNameInSignature n _) = rangeOf n
  rangeOf (InconsistentNameInAppForm n _)   = rangeOf n
  rangeOf (ClausePatternCountMismatch r _ _ _) = r
  rangeOf (ExportedClausesWithoutGiven r _) = r
  rangeOf (DefinitionInMixfixForm r _ _) = r
  rangeOf (ClauseInMixfixForm r _) = r
  rangeOf (CheckInfo _ mr)                  = mr
  rangeOf (RegulativeActorMismatch p _ _)   = rangeOf p
  rangeOf (JoinWithoutEvery j)              = rangeOf j
  rangeOf (EmptyBreachBy e)                 = rangeOf e
  rangeOf (BreachByListNeedsPartyType e)    = rangeOf e
  rangeOf (ContinuationWithoutJoin e)       = rangeOf e
  rangeOf (WhoseWithoutCast _ e)            = rangeOf e
  rangeOf (WhoseNotAField n _ _)            = rangeOf n
  rangeOf (WhoseOperandNotBare e)           = rangeOf e
  rangeOf (ActionPatternReference n _)      = rangeOf n
  rangeOf (FractionalTraceStamp _ r)        = r
  rangeOf (ActionPatternNotComparable e _)  = rangeOf e
  rangeOf (ActionPatternNotComparableSlot e _) = rangeOf e
  rangeOf (ActionPatternNotComparableHolds e _) = rangeOf e
  rangeOf (ActionPatternNotComparableNames n _) = rangeOf n
  rangeOf (AnchorUnavailable _ a _)         = rangeOf a
  rangeOf (LifecycleUnavailable _ e _)      = rangeOf e
  rangeOf (ReadNormRefused _ e)             = rangeOf e
  rangeOf (ArmingUnavailable e)             = rangeOf e
  rangeOf (AnchorNotAnInstant _ e _)        = rangeOf e
  rangeOf (OpeningNotAnInstant e _)         = rangeOf e
  rangeOf (LastDayNotADay d _)              = rangeOf d
  rangeOf (AbsoluteEdgeAnchored a)          = rangeOf a
  rangeOf (EmptyWindow d _ _)               = rangeOf d
  rangeOf (NegativeWindowOffset _ e _)      = rangeOf e
  rangeOf (NonWholePeriodCount e _ _)       = rangeOf e
  rangeOf (BeforeOnJoinLine d)              = rangeOf d
  rangeOf (FixityAnnotationMalformed mr _)  = mr
  rangeOf (NonassertableOnNonDefinition _ _ mr) = mr
  rangeOf (EndsBecauseOnNonDefinition _ _ mr) = mr
  rangeOf (EndsBecauseNeedsReason _ mr) = mr
  rangeOf (ImportUnderHeading _ mr _) = mr
  rangeOf (EndsBecauseNoted n) = n.at
  rangeOf (FixityReassociationClash mr _ _) = mr
  rangeOf (CheckWarning (FixityIgnoredNonBinary _ mr)) = mr
  rangeOf (CheckWarning (LifecycleNounHidesName _ mr _ _)) = mr
  rangeOf (CheckWarning (NowInGuard _ mr)) = mr
  rangeOf (CheckWarning (NlgOmitsNoInput _ mr)) = mr
  -- The clause-head hull anchors the warning; it wins over the enclosing
  -- WhileCheckingDecide context range via @rangeOf e <|> rangeOf ctx@ above.
  rangeOf (CheckWarning (PatternClausesMissing r _ _ _)) = Just r
  rangeOf (CheckWarning (PatternClauseUnreachable r _ _)) = Just r
  rangeOf (CheckWarning (ClauseAnnotationUnused r _ _ _ _)) = Just r
  rangeOf (CheckWarning (ClauseArityChanged r _ _ _)) = Just r
  rangeOf (CheckWarning (DeprecatedAssume info)) = rangeOf info.name
  rangeOf (TypicallyRemoved info) = info.range <|> rangeOf info.name
  rangeOf (WithalRemoved info) = info.range <|> rangeOf info.name
  rangeOf (CheckWarning (DeprecatedExactly info)) = info.range
  rangeOf (CheckWarning (PercentReachChanged c)) = c.range
  rangeOf (CheckWarning (ListHoldsOnlyBullets r _)) = r
  rangeOf (CheckWarning (RenamedBuiltin r _ _)) = Just r
  rangeOf (CheckWarning (RenamedLifecycleNoun r _ _)) = r
  rangeOf (CheckWarning (DatedTimeOfTheAction r _ _ _)) = r
  rangeOf (CheckWarning (LestWithoutDeadline info)) = info.range
  rangeOf (CheckWarning (SiblingLedgerRead w)) = w.compound
  rangeOf (CheckWarning (SameRuleOnBothSides c)) = c.compound
  rangeOf (CheckWarning (EndingRemark n)) = n.site
  rangeOf (CheckWarning (CycleAlarm w)) = w.at
  rangeOf (CheckWarning (OpenedFieldShadowsDefinition s)) = rangeOf s.fieldRead
  rangeOf (OutsideMeaningNotTaken n)        = rangeOf n.usedName
  rangeOf (SuspiciousBinderPattern b _)     = rangeOf b
  rangeOf (SuspiciousClausePattern _ _ b _) = rangeOf b
  rangeOf (MisattachedSectionGiven n _)     = rangeOf n
  rangeOf (UnreadImplicitSupply _ b)        = rangeOf b
  rangeOf (AmbiguousImplicitSupply _ r)     = rangeOf r
  rangeOf (MisdeliveredImplicitSupply _ r _) = rangeOf r
  rangeOf (AmbiguousRootBinders r _ _)      = rangeOf r
  rangeOf (ImplicitCrossesImport r _)       = rangeOf r
  rangeOf (RestatedSectionBinder n)         = rangeOf n
  rangeOf (JsonDecodeAtTypeParameter r _ _) = rangeOf r
  rangeOf (JsonDecodePassedAtTypeParameter r _ _ _) = rangeOf r
  rangeOf (JsonDecodeWithoutType r _)       = rangeOf r
  rangeOf (UpdateNeedsBrackets _ mr)        = mr
  rangeOf (DuplicateUpdateField n)          = rangeOf n
  rangeOf (DuplicateNamedInput n _)         = rangeOf n
  rangeOf (LetOverSectionInput n)           = rangeOf n
  rangeOf (LetOverFileDefinition n)         = rangeOf n
  rangeOf (OpenedFieldCollisionAtRead c)    = rangeOf c.fieldRead
  rangeOf (OpenedFieldCollisionAtOpening _ b _) = rangeOf b.binderName
  rangeOf (OpenedFieldCaptured c)           = rangeOf c.fieldRead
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
-- import PATH: when each module imports prelude and every earlier module, the
-- k-th held 2^k copies of each of the prelude's mixfix functions, all
-- deep-forced with the rest of its 'TypeCheckResult', and
-- 'lookupByFirstKeyword' returned the product of two such lists
-- (smucclaw\/l4-ide#1008). Dropping an equal later copy changes no reader:
-- the @tryMatch...@ functions in "L4.TypeCheck" stop at the first candidate
-- that matches (and 'L4.TypeCheck.tryMatchAnyPattern' keeps the first error),
-- and the rest test for any candidate, 'List.nub' the declared fixities, or
-- build a 'Map.fromList' keyed by 'Unique'.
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

-- | The @TYPICALLY@ default of one rule input or record field, as the checker
-- keeps it for the sites that leave it out.
data InputDefault = MkInputDefault
  { owner      :: !Name
    -- ^ The rule or record constructor that declares the input or field, named
    -- as its declaration writes it, behind the headings it is declared under
    -- (@Pricing.scaled@; 'L4.TypeCheck.qualifiedOwner'): not an @AKA@ alias, and
    -- a mixfix rule by the name it is declared with. A rule declared at the top
    -- of a file, or in a @WHERE@ or @LET@, has no heading to name and stays
    -- bare. This is the name the evaluator's report gives for the default
    -- ('L4.Syntax.DefaultFill'), so it must not depend on how a site spelled
    -- the callee.
  , binder     :: !Name
    -- ^ The input or field, as declared.
  , declaredAt :: !(Maybe SrcRange)
    -- ^ The @TYPICALLY@ that gave the value.
  , value      :: !(Expr Resolved)
    -- ^ The checked default: a literal or a nullary constructor.
  }
  deriving stock (Eq, Generic, Show)
  deriving anyclass (NFData)

-- | How much the check for missing branches, and for missing clauses, works out
-- and lists before it stops ('L4.TypeCheck.usualListCaps').
data ListCaps = MkListCaps
  { uncoveredSets :: !Int -- ^ 'L4.TypeCheck.maxUncoveredNablas'
  , missingListed :: !Int -- ^ 'L4.TypeCheck.maxMissingSuggestions'
  , firstListed   :: !Int -- ^ 'L4.TypeCheck.maxOverflowSuggestions'
  }
  deriving stock (Eq, Generic, Show)
  deriving anyclass (NFData)

-- | The defaults a rule or a record constructor declares, keyed by its
-- 'Unique', then by the 'Unique' of the input or field that carries each.
type InputDefaults = Map Unique (Map Unique InputDefault)

data CheckEnv =
  MkCheckEnv
    { moduleUri            :: !NormalizedUri
    , environment          :: !Environment
    , entityInfo           :: !EntityInfo
    , functionTypeSigs     :: !(Map SrcRange FunTypeSig)
    , declTypeSigs         :: !(Map SrcRange DeclTypeSig)
    , declareDeclarations  :: !(Map SrcRange (DeclChecked (Declare Resolved)))
    , assumeDeclarations   :: !(Map SrcRange (DeclChecked (Assume Resolved)))
    , mixfixRegistry       :: !MixfixRegistry
    -- ^ Registry of mixfix functions indexed by their first keyword
    , computedFields       :: !(Map RawName (Set RawName))
    -- ^ Map from record type RawName to set of computed field RawNames.
    -- Used to produce better error messages when a user tries to supply
    -- a computed field in a record constructor.
    , sectionBinderNames   :: !(Set RawName)
    -- ^ The names this module's section-level @GIVEN@s bind (R4), read off the
    -- parsed module before desugaring. They are the names a @WITH@ site may
    -- supply /in addition to/ the callee's declared parameters: after
    -- 'L4.Discharge.dischargeModule' each of them is a trailing parameter of
    -- every definition that reads it, but the read-set is a whole-module fact
    -- and is not known while a single body is being checked. So the checker
    -- accepts the supply on the strength of the name being a binder, and the
    -- read-set is what 'L4.Discharge' matches it against.
    --
    -- Deliberately NOT unioned across imports ('unionImportedCheckEnv' resets
    -- it): discharge does not cross @IMPORT@, so an imported module's binder is
    -- not suppliable here.
    , fileDefinitions      :: !(Set RawName)
    -- ^ The names of the rules and @ASSUME@s this file defines, in any section
    -- ('L4.TypeCheck.fileDefinitionNames'). Not unioned across imports: a @LET@
    -- over a name of an imported file is not refused.
    , sectionBinderDecls   :: !(Map RawName [SectionBinderDecl])
    -- ^ The same binders as 'sectionBinderNames', keyed the same way, but
    -- carrying the heading path and the declared type of each
    -- ('L4.Desugar.collectSectionBinderDecls'). This is what lets
    -- 'L4.TypeCheck.implicitSupply' check a @WITH@ supply against the type the
    -- BINDER was declared with instead of against the caller's resolution of
    -- the spelling (R-X2, smucclaw\/l4-ide#956).
    --
    -- Reset across imports for the same reason 'sectionBinderNames' is.
    , visibleInputDefaults :: !InputDefaults
    -- ^ The @TYPICALLY@ defaults of every rule input and record field this
    -- module can see, keyed by the rule or record constructor that declares
    -- them. A named application ('L4.TypeCheck.supplyAppNamed') that leaves one
    -- out reads the value from here instead of reporting it missing
    -- (TYPICALLY-ONE-BEHAVIOUR-SPEC.md W4 and W5). Unlike 'functionTypeSigs'
    -- this accumulates: a @WHERE@ body can still see its enclosing rules'.
    , importedOperatorInputs :: !OperatorInputs
    -- ^ 'OperatorInputs' of the imported modules.
    , importedImplicitReaders :: !(Set Unique)
    -- ^ Definitions in IMPORTED modules whose read-set is non-empty: they take
    -- section binders as parameters once their own module is discharged, and
    -- discharge does not cross @IMPORT@, so this module can neither supply
    -- them nor see them in an export schema.
    --
    -- Unlike every other section-binder field this one IS carried across the
    -- boundary — it is the only thing an importer can know about a dependency's
    -- implicits, and 'L4.Export.validateExportImplicitImports' refuses an
    -- @\@export@ that reaches one (§11.19, defect OF-7).
    , importedUntypedAssumeReaders :: !UntypedAssumeReaders
    -- ^ Names in IMPORTED modules that read an @ASSUME@ with no type written.
    -- See 'L4.Export.validateExportUntypedAssumes'.
    , inNonexhaustiveDecide      :: !Bool
    -- ^ Are we checking the body of a definition its author decorated
    -- @\@nonexhaustive@ (deliberately not defined for all inputs)? If so, the
    -- non-exhaustive-CONSIDER warning is suppressed; redundancy warnings
    -- stay active. Set via 'local' in @inferDecide@.
    , enclosingObligation  :: !(Maybe EnclosingObligation)
    -- ^ The obligation whose @HENCE@ or @LEST@ we are inside, if any — what
    -- the lifecycle anchors of an anchored @WITHIN@ refer to (R-Q7B). Set
    -- via 'local' in 'L4.TypeCheck.checkDeontonBody'; @Nothing@ at the top
    -- level and, like 'inNonexhaustiveDecide', never carried across imports.
    , heldBackBinders      :: ![(Resolved, HeldBackWhy)]
    -- ^ The names that an action's pattern binds, where the @HENCE@ that is
    -- being checked runs without a value for them ('HeldBackWhy'), in the
    -- order they are met, innermost first. They are not in scope there, and a
    -- name read there that is not found as anything else is reported as one of
    -- them ('NameHasNoValueHere') where 'outOfScope' would report it unknown.
    -- Set via 'local' in 'L4.TypeCheck.checkDeontonBody'; empty at the top
    -- level and never carried across imports.
    , toALastDay           :: !(Maybe Bool)
    -- ^ Are we in the part of an @EXPIRES@ ('Just'), and not in a remedy there, which
    -- the last day does not touch ('True')? There a rule with no @WITHIN@ is due
    -- on the last day, so its @LEST@ can be reached ('L4.TypeCheck.inferEnded').
    -- Never carried across imports.
    , onJoinLine           :: !Bool
    -- ^ Are we checking a join line's own @WITHIN@ (its duration or its
    -- anchor)? There a lifecycle VALUE (@THE JOIN@ \/ @THE DEADLINE@,
    -- 'L4.TypeCheck.checkLifecycle') is refused as the bare anchor is
    -- (refusal 3, §5.1.1.1): that @WITHIN@ is what defines both. Set via
    -- 'local' in 'L4.TypeCheck.checkDeadline'; never carried across imports.
    , datedTraceList       :: !Bool
    -- ^ Are we checking the events written in a @#TRACE@ whose start is a
    -- @DATE@ (a dated trace, Time Units card U4, accepted 2026-12-02)? There
    -- each event's @AT@ is a @DATE@ ('L4.TypeCheck.inferEvent') and so is
    -- the argument of a @WAITUNTIL@ written in the list. Set via 'local' in
    -- 'L4.TypeCheck.inferDirective'; an event built anywhere else is
    -- checked with a NUMBER stamp, as before.
    , inGuard              :: !Bool
    -- ^ Are we checking a @PROVIDED@ guard? There @THE TIME OF THE ACTION@ is bound to
    -- the stamp of the event being matched ('L4.EvaluateLazy.Machine'),
    -- and nowhere else is it ('L4.TypeCheck.checkLifecycle'). Set via
    -- 'local' in 'L4.TypeCheck.checkAction'; never carried across imports.
    , inOwnSlots           :: !Bool
    -- ^ Are we checking one of a deonton's own slots — its party, its action
    -- and @PROVIDED@, its @AFTER@ and @WITHIN@, an @EVERY@'s join line? The
    -- machine evaluates those in the obligation's environment as it is
    -- armed, where @THE ARMING@ is bound ('L4.EvaluateLazy.Machine.withOwnArming';
    -- on a join line 'L4.EvaluateLazy.Machine.joinLineEnv'). With
    -- 'enclosingObligation' (a @HENCE@ or @LEST@, where the hand-off binds
    -- it), this is exactly where @THE ARMING@ as a value may be read
    -- (refusal 8, §5.1.1.1; card B1c). An @EVERY@'s @IN@ roll and
    -- @WHO@\/@WHOSE@ filter are NOT among the slots: the roll call reads
    -- them in the @EVERY@'s environment, before any member is armed. Set via
    -- 'local' in 'L4.TypeCheck.checkDeonton' and
    -- 'L4.TypeCheck.checkDeontonBody', inherited by everything checked
    -- inside, and never carried across imports.
    , errorContext         :: !CheckErrorContext
    , sectionStack         :: ![NonEmpty Text]
    , listCaps             :: !ListCaps
    , localBindings        :: !(Set Unique)
    -- ^ Uniques of the lexical LOCAL bindings currently in scope: function
    -- parameters, WHERE\/LET bindings, pattern variables, and type variables.
    -- These are introduced during body inference (via 'extendKnownMany') as
    -- opposed to section- or top-level module bindings (introduced via
    -- 'extendKnownGlobalMany'). Locals take ABSOLUTE priority over any
    -- section\/top-level\/imported binding of the same name during resolution
    -- (lexical shadowing), so we must track them explicitly: they are absent
    -- from 'sectionPaths', which otherwise conflates them with top-level and
    -- imported bindings.
    , inputAt              :: !(Map SrcRange Unique)
    -- ^ The input that each @GIVEN@ line of the rules being checked declares,
    -- by where the line writes its name (an enclosing rule's too, while one of
    -- its @WHERE@ or @LET@ definitions is checked). An input that the rule's
    -- head does not name has no place of its own in the source, so this is how
    -- it is told from another thing of its name ('L4.TypeCheck.checkOpenedRead').
    , keptPlaceholders     :: !(Set Unique)
    -- ^ Uniques, all of them also in 'localBindings', of the names that a
    -- regulative action's pattern kept as the placeholder of an argument it
    -- refused as a function ('L4.TypeCheck.inferPatternAt', @keepAsPlaceholder@):
    -- ``MUST hand count`` with a field @count@ and a function @count@. They are
    -- lexical locals in every way but one: they do not give locals their
    -- absolute priority over a section-level, top-level or imported binding of
    -- the same name. The placeholder stays in the running beside whatever the
    -- name resolves to without it, and type-direction chooses, so that a later
    -- use of the name that applies it (@count items@) finds the function, and a
    -- later use that compares it (@count > 0@) finds the placeholder. Set by
    -- 'extendKnownBound'.
    , skipDeferred         :: !Bool
    -- ^ Run the check without the branches that resolve a name to a binding
    -- the checker has not inferred yet and that lies off the section ancestry
    -- ('resolveTermFilteredIn', FIX D), whenever a branch that does not is
    -- left. Set by 'pruneAvoidingDeferred' for its first try of a top-level
    -- check, and never anywhere else; a first try that comes out as one
    -- error-free answer is that answer ('pruneAvoidingDeferred' says why), and
    -- any other result is thrown away for a run with the flag off.
    , knownHeads           :: Map CallPlace ArgHeads
    -- ^ What the calls inside the call that is being checked can come out as,
    -- as far as the overload pre-filter worked it out
    -- for that call ('L4.TypeCheck.appCandidateFilter'), so that it does not go
    -- through a long chain again for each link of it.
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
    , openedPhraseItems    :: !(Map SrcRange PhraseOpening)
    -- ^ The names in phrases that an opened field has, by where they are
    -- written ('L4.Desugar.openFields'): each is the field where its phrase
    -- reads it as a value, and the name in scope where it reads it as a
    -- function applied or as a word ('L4.TypeCheck.phraseOutcome').
    , openedReads          :: !(Map SrcRange OpenedBinderDecl)
    -- ^ The bare reads of a field that 'L4.Desugar.openFields' rewrote to
    -- @r's f@, by where each is written, with the binder the field was
    -- opened from ('L4.TypeCheck.checkOpenedRead').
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
    -- expected type to catch an accidental capture (this is the behaviour
    -- @34a7c1c5@ already shipped).
  | InActionArgument
    -- ^ An argument slot inside an action pattern, at any depth. R1 applies
    -- and so does the R5 notice: this is the position that had no net.
  deriving stock (Eq, Generic, Show)
  deriving anyclass (NFData)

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
-- the exhaustiveness design doc).
unionImportedCheckEnv :: CheckEnv -> Environment -> EntityInfo -> MixfixRegistry -> OperatorInputs -> Set Unique -> InputDefaults -> UntypedAssumeReaders -> CheckEnv
unionImportedCheckEnv accEnv depEnvironment depEntityInfo depMixfixRegistry depOperatorInputs depImplicitReaders depInputDefaults depUntypedAssumeReaders =
  MkCheckEnv
    { moduleUri = accEnv.moduleUri
    , environment = Map.unionWith List.union accEnv.environment depEnvironment
    , entityInfo = Map.union accEnv.entityInfo depEntityInfo
    , functionTypeSigs = Map.empty
    , declTypeSigs = Map.empty
    , declareDeclarations = Map.empty
    , assumeDeclarations = Map.empty
    , mixfixRegistry = unionMixfixRegistry accEnv.mixfixRegistry depMixfixRegistry
    , computedFields = Map.empty
    , sectionBinderNames = mempty
    , sectionBinderDecls = mempty
    , fileDefinitions = mempty
    , visibleInputDefaults = Map.union accEnv.visibleInputDefaults depInputDefaults
    , importedOperatorInputs = Map.union accEnv.importedOperatorInputs depOperatorInputs
    , importedImplicitReaders =
        Set.union accEnv.importedImplicitReaders depImplicitReaders
    , importedUntypedAssumeReaders =
        Map.union accEnv.importedUntypedAssumeReaders depUntypedAssumeReaders
    , inNonexhaustiveDecide = False
    , enclosingObligation = Nothing
    , heldBackBinders = []
    , toALastDay = Nothing
    , onJoinLine = False
    , datedTraceList = False
    , inGuard = False
    , inOwnSlots = False
    , errorContext = None
    , sectionStack = []
    , listCaps = accEnv.listCaps
    , localBindings = Set.empty
    , inputAt = Map.empty
    , keptPlaceholders = Set.empty
    , knownHeads = Map.empty
    , skipDeferred = False
    , actionPatternPos = NotInActionPattern
    , unlessOperand = Nothing
    , scopeDepth = 0
    , bindingDepths = Map.empty
    , openedPhraseItems = Map.empty
    , openedReads = Map.empty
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
  , isKeptPlaceholder :: !Bool
  -- ^ Is this the placeholder of an action argument that the pattern refused as
  -- a function, kept for the rest of the rule? Made by 'makeKeptPlaceholder'
  -- and read by 'extendKnownBound', which records it in
  -- 'CheckEnv.keptPlaceholders'.
  }
  deriving stock (Eq, Generic, Show)
  deriving anyclass (NFData)

-- | A call as it is written: the name it calls, if it is known yet, and where its
-- arguments are. Its own range is no part of it: as an operand of an operator it
-- gets the operator's keyword too, when that is checked.
type CallPlace = (Maybe RawName, [SrcRange])

-- | A conservative approximation of the possible result-type heads of an
-- argument expression ('L4.TypeCheck.appCandidateFilter').
data ArgHeads
  = AHUnknown
    -- ^ no usable bound; never prune based on this argument
  | AHRigid (Set Unique)
    -- ^ in every branch of the argument's own inference that can still
    -- succeed, the argument's type (after synonym expansion) is headed by one
    -- of these rigid constructors. With none of them, no branch can succeed
  deriving stock (Eq, Generic, Show)
  deriving anyclass (NFData)

-- | A search: what it does depends on the path it is on, the environment and the
-- state, and it answers with every outcome it has.
newtype Check a =
  MkCheck (CheckPath -> CheckEnv -> CheckState -> [(With CheckErrorWithContext a, CheckState)])

-- | The path that a search is on (Note [A path that has failed]). It is beside the
-- environment and not in it: every step reads it, and to read it there would work
-- out, and keep, an environment at every step that changes it.
data CheckPath
  = PathGoesOn
    -- ^ nothing on it has failed, and every outcome is looked at
  | PathHasFailed
    -- ^ it carries an error already, and only the last outcome is looked at

-- | Run a search whose outcomes are all looked at, whatever the path it is on.
runCheck :: Check a -> CheckEnv -> CheckState -> [(With CheckErrorWithContext a, CheckState)]
runCheck (MkCheck f) = f PathGoesOn

-- | Go on along a path.
runOn :: CheckPath -> CheckEnv -> CheckState -> Check a -> [(With CheckErrorWithContext a, CheckState)]
runOn path e s (MkCheck f) = f path e s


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
    , inputDefaults  :: !InputDefaults
    -- ^ The @TYPICALLY@ defaults of every rule input and record field this
    -- module declares, plus those it inherited from its dependencies, so a chain
    -- of imports carries them all the way out. An importer merges this into
    -- 'CheckEnv.visibleInputDefaults', which is what lets a named application of an
    -- imported rule, or a construction of an imported record, leave a defaulted
    -- input or field out (TYPICALLY-ONE-BEHAVIOUR-SPEC.md W4 and W5).
    , operatorInputs :: !OperatorInputs
    -- ^ This module's 'OperatorInputs' and those of its imports.
    , implicitReaders :: !(Set Unique)
    -- ^ Definitions with a non-empty read-set: this module's own, plus those
    -- it inherited from its dependencies, so a chain of imports carries them
    -- all the way out. An importer merges this into
    -- 'CheckEnv.importedImplicitReaders' and refuses an @\@export@ that
    -- reaches one (§11.19). Carried across the import boundary for that reason
    -- alone; nothing else reads it.
    , untypedAssumeReaders :: !UntypedAssumeReaders
    -- ^ The names that read an @ASSUME@ with no type: this module's own, plus
    -- those it inherited from its dependencies. An importer merges this into
    -- 'CheckEnv.importedUntypedAssumeReaders' and refuses an @\@export@ that
    -- reaches one.
    , sectionPaths   :: !SectionPaths
    -- ^ Where every binding this module can see was defined, section-wise: its
    -- own bindings and, transitively, those of everything it imports. Carried
    -- across the import boundary so that an importer can name an imported
    -- binding under the section that defines it — today in ambiguity
    -- diagnostics, which otherwise offer the reader an option spelled exactly
    -- like the ambiguous name. See 'SectionPaths'.
    }

-- -------------------
-- Instances for Check
-- -------------------

instance Functor Check where
  fmap = liftM

instance Applicative Check where
  pure x =
    MkCheck $ \_ _ s -> [(Plain x, s)]
  (<*>) = ap

-- Note [A path that has failed]
-- ~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
--
-- An outcome that carries an error ('viableCandidate') is a failure whatever
-- comes after it, and nothing that reads a list of outcomes reads a failure in it
-- except the LAST outcome of the list: 'prune' shows that one when it finds
-- nothing to choose, 'softprune' keeps it, and the others look at the viable
-- ones. The check used to go on from a failure as it goes on from a success, and
-- each use of a name with several meanings multiplied the failures that were on
-- the way already (legalese/l4-ide#1254, #1250).
--
-- So a failure goes on as ONE outcome, the last of those it would have gone on
-- as, and lazily: the errors it has so far are there at once, which is all that
-- the counting of outcomes looks at, and the rest of the check is run only if the
-- outcome is the one that is shown. While it runs ('PathHasFailed'), each step goes on
-- from the last outcome of the step before it. What counts the outcomes of a
-- search of its own ('prune', 'softprune', 'forkWithLazyFallback', 'orElse' and
-- the like) looks at all of them ('runCheck'), because what it answers with
-- depends on them all.
--
-- The errors shown, and their order, are what they were: the last outcome of a
-- list of failures is the last outcome of the last of them.

-- This is small so that it is inlined where it is used, which a deep check needs:
-- what is not the common case, an outcome with nothing reported on a path that goes
-- on, is in functions of its own.
instance Monad Check where
  (>>=) :: forall a b. Check a -> (a -> Check b) -> Check b
  m >>= f =
    MkCheck $ \ path e s ->
      case path of
        PathGoesOn -> concatMap
          (\ (w, s') -> case w of
            Plain a -> runOn PathGoesOn e s' (f a)
            With {} -> goOnReported e f w s')
          (runOn PathGoesOn e s m)
        PathHasFailed -> goOnFromLast e f (runOn PathHasFailed e s m)

-- | Go on from an outcome that has reported something: along every path, if it was
-- no error.
goOnReported
  :: CheckEnv -> (a -> Check b) -> With CheckErrorWithContext a -> CheckState
  -> [(With CheckErrorWithContext b, CheckState)]
goOnReported e f w s
  | viableCandidate w = distributeWith (fmap (runOn PathGoesOn e s . f) w)
  | otherwise         = [goOnFailed e f w s]
{-# NOINLINE goOnReported #-}

-- | On a path that has failed: go on from the last outcome alone.
goOnFromLast
  :: CheckEnv -> (a -> Check b) -> [(With CheckErrorWithContext a, CheckState)]
  -> [(With CheckErrorWithContext b, CheckState)]
goOnFromLast e f = \ case
  []     -> []
  o : os -> let (w, s) = List.last (o : os) in [goOnFailed e f w s]
{-# NOINLINE goOnFromLast #-}

-- | Go on from a failure, as the last of the outcomes there are.
goOnFailed
  :: CheckEnv -> (a -> Check b) -> With CheckErrorWithContext a -> CheckState
  -> (With CheckErrorWithContext b, CheckState)
goOnFailed e f w s = case w of
  With x w' -> let r = goOnFailed e f w' s in (With x (fst r), snd r)
  Plain a   -> case runOn PathHasFailed e s (f a) of
    []     -> error "internal error: a check that had failed went on to no outcome at all"
    o : os -> List.last (o : os)

instance MonadState CheckState Check where
  get :: Check CheckState
  get = MkCheck $ \_ _ s -> [(Plain s, s)]

  put :: CheckState -> Check ()
  put s = MkCheck $ \_ _ _ -> [(Plain (), s)]

instance MonadReader CheckEnv Check where
  ask = MkCheck \_ e s -> [(Plain e, s)]
  local f c = MkCheck \path e s -> runOn path (f e) s c

instance MonadWith CheckErrorWithContext Check where
  with :: CheckErrorWithContext -> Check ()
  with e = MkCheck $ \_ _ s -> [(With e (Plain ()), s)]

instance Alternative Check where
  empty :: Check a
  empty = MkCheck $ \_ _ _ -> []

  (<|>) :: Check a -> Check a -> Check a
  (<|>) m1 m2 = MkCheck $ \path e s -> runOn path e s m1 ++ runOn path e s m2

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
  addError (OutOfScopeError n t)
  u <- newUnique
  pure (OutOfScope u n)

-- | 'outOfScope' for a name read as a value ('resolveTermFilteredIn'): where
-- it is spelled like a name that an action binds and this follow-up has no
-- value for ('CheckEnv.heldBackBinders'), it is reported as that. Not for a
-- type or a field label, which are other things of the same spelling.
outOfScopeTerm :: Name -> Type' Resolved -> Check Resolved
outOfScopeTerm n t = do
  held <- asks (.heldBackBinders)
  case [ (b, why) | (b, why) <- held, rawName (getOriginal b) == rawName n ] of
    (b, why) : _ -> do
      addError (NameHasNoValueHere n b why)
      u <- newUnique
      pure (OutOfScope u n)
    []           -> outOfScope n t

ambiguousTerm :: Name -> [(Resolved, Type' Resolved)] -> Check Resolved
ambiguousTerm n xs = do
  xs' <- traverse (\(r, t) -> (, t) <$> sectionQualified r) xs
  addError (AmbiguousTermError n xs')
  u <- newUnique
  pure (OutOfScope u n)

ambiguousType :: Name -> [(Resolved, Kind)] -> Check Resolved
ambiguousType n xs = do
  xs' <- traverse (\(r, k) -> (, k) <$> sectionQualified r) xs
  addError (AmbiguousTypeError n xs')
  u <- newUnique
  pure (OutOfScope u n)

-- | Re-spell a resolution candidate under its defining section, for the
-- ambiguity diagnostics only: an @x@ defined in @§ a@ \/ @§§ b@ is listed as
-- @a.b.x@. That is at once the section the reader needs in order to see why
-- the candidates are co-equal (two siblings, say, neither on the reference's
-- ancestry) and the spelling that disambiguates. Top-level and imported
-- candidates (no recorded section path) and already-qualified names are left
-- alone. Only the referring spelling changes: the 'Unique' and the original
-- (defining) occurrence — hence the "defined at" range — are untouched.
sectionQualified :: Resolved -> Check Resolved
sectionQualified r = do
  paths <- use #sectionPaths
  pure (sectionQualifiedWith paths r)

-- | 'sectionQualified' against an already-read 'SectionPaths'.
--
-- The whole-module implicit checks ('L4.TypeCheck.doCheckProgramWithDependencies')
-- run outside 'Check', on the finished module, and need the same spelling; the
-- two must not drift, so there is one body and 'sectionQualified' is the
-- 'Check'-flavoured wrapper around it.
sectionQualifiedWith :: SectionPaths -> Resolved -> Resolved
sectionQualifiedWith paths r =
  case (r, Map.lookup (getUnique r) paths) of
    (Ref n u o, Just secs)
      | NormalName t <- rawName n
      , Just qual <- nonEmpty ((\(h :| _) -> h) <$> secs)
      -> Ref (MkName (getAnno n) (QualifiedName qual t)) u o
    _ -> r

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

-- | Record, for each given 'Unique', the section path (the current
-- 'sectionStack') at which it was registered. This is what enables
-- lexical (nearest-enclosing-section) resolution of unqualified names.
--
-- Top-level bindings (empty section path) are not recorded: their absence
-- from the map is interpreted as the empty path by 'sectionProximity'.
recordSectionPath :: [NonEmpty Text] -> [Unique] -> Check ()
recordSectionPath []    _  = pure ()
recordSectionPath path us =
  modifying' #sectionPaths $ \m ->
    foldl' (\acc u -> Map.insert u path acc) m us

-- | How "close" a candidate binding's section path is to the section in which
-- an unqualified reference occurs.
--
-- Returns @Just 0@ when the candidate is defined in the very same section,
-- @Just 1@ for the immediately enclosing parent section, and so on. Top-level
-- bindings (empty candidate path) are ancestors of every section, at a distance
-- equal to the current nesting depth.
--
-- Returns 'Nothing' when the candidate is not on the current section's ancestry
-- chain (e.g. a sibling section, a cousin, or an imported binding). Such
-- candidates are not brought into lexical scope by this proximity mechanism.
sectionProximity :: [NonEmpty Text] -> [NonEmpty Text] -> Maybe Int
sectionProximity current candidate
  | candidate `List.isPrefixOf` current = Just (length current - length candidate)
  | otherwise                           = Nothing

-- | Filter a set of viable resolution candidates down to those in the nearest
-- enclosing section, implementing lexical scoping with shadowing.
--
-- Given the current module URI, the current section stack, a map of each
-- candidate's defining section path, and the viable candidates (each tagged
-- with its 'Unique'):
--
--   * IMPORTED candidates (whose 'Unique' belongs to another module) are never
--     ranked by proximity and are never eliminated: they remain co-equal
--     viable candidates. This preserves spec §5.5 — a same-typed collision
--     between an import and a local section binding stays ambiguous rather than
--     being silently shadowed — and keeps cross-module overloads (e.g. the
--     builtin comparison operators) available for type-directed resolution.
--   * Among the CURRENT module's candidates: if any lie on the current
--     section's ancestry (same section, parent, ..., top level), keep only
--     those at the /minimum/ proximity (the nearest enclosing section), and
--     drop farther ancestors and off-ancestry siblings. Ties at the same
--     proximity are left for the caller to disambiguate (type-directed
--     'choose', else ambiguity error). Imported candidates are always retained
--     alongside the nearest ancestors.
--   * If no current-module candidate lies on the ancestry, fall back to /all/
--     viable candidates, preserving the pre-existing flat-scope behaviour.
--
-- The 'Unique' of each kept candidate is returned alongside it so that callers
-- can de-duplicate (the same candidate can be surfaced from several type
-- groups; see 'selectByProximityPerType').
selectByProximity
  :: forall a
   . NormalizedUri
  -> [NonEmpty Text]
  -> Map Unique [NonEmpty Text]
  -> [(Unique, a)]
  -> [(Unique, a)]
selectByProximity curUri current paths viable =
  case ancestors of
    [] -> viable
    _  ->
      let nearest = minimum (fmap (\(_, _, d) -> d) ancestors)
      in [ (u, a) | (u, a, d) <- ancestors, d == nearest ] ++ imports
  where
    isImport :: Unique -> Bool
    isImport u = u.moduleUri /= curUri

    -- Candidates from other modules: never filtered out by proximity.
    imports :: [(Unique, a)]
    imports = [ (u, a) | (u, a) <- viable, isImport u ]

    -- Current-module candidates that sit on the current section's ancestry,
    -- tagged with their proximity distance.
    ancestors :: [(Unique, a, Int)]
    ancestors =
      [ (u, a, d)
      | (u, a) <- viable
      , not (isImport u)
      , Just d <- [sectionProximity current (Map.findWithDefault [] u paths)]
      ]

-- | An annotation-insensitive skeleton of a 'Type'' Resolved', used purely as a
-- grouping key when deciding which resolution candidates are "the same type".
--
-- Structural equality on 'Type'' Resolved' cannot be used directly because it
-- includes source annotations, so e.g. two @NUMBER@ occurrences at different
-- locations would compare unequal. This skeleton keys type constructors by the
-- 'Unique' of their head and drops all annotations, so it treats two @NUMBER@s
-- as equal while keeping genuinely different types (@STRING@, @MAYBE NUMBER@,
-- ...) distinct — exactly what overload-preserving shadowing needs.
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

-- | Whether a 'TypeKey' is an unresolved inference variable (a wildcard for
-- the purpose of proximity-first resolution; see 'selectByProximityPerType').
isInfVarKey :: TypeKey -> Bool
isInfVarKey (TyKInfVar _) = True
isInfVarKey _             = False

-- | Whether a 'TypeKey' still contains an unresolved inference variable
-- ANYWHERE — the mark of a candidate whose definition has not yet been
-- inferred at the point of reference (a function-shaped @DECIDE@ with a
-- @GIVEN@ but no @GIVETH@ has key @TyKFun [..] (TyKInfVar _)@ until then).
-- Used to mark the branch that chooses such a candidate, never to shadow;
-- see 'resolveTermFilteredIn' and 'prune'.
hasInfVarKey :: TypeKey -> Bool
hasInfVarKey = \ case
  TyKType       -> False
  TyKApp _ ks   -> any hasInfVarKey ks
  TyKFun ks k   -> any hasInfVarKey ks || hasInfVarKey k
  TyKForall _ k -> hasInfVarKey k
  TyKInfVar _   -> True

-- | Stable grouping by an equality key (first-seen order preserved, both for
-- the groups and within each group). Small candidate lists, so the quadratic
-- cost is irrelevant.
groupByKey :: forall k a. Eq k => (a -> k) -> [a] -> [(k, [a])]
groupByKey key = foldl' insertItem []
  where
    insertItem :: [(k, [a])] -> a -> [(k, [a])]
    insertItem acc x =
      let k = key x
      in case List.lookup k acc of
           Just _  -> [ (k', if k' == k then xs <> [x] else xs) | (k', xs) <- acc ]
           Nothing -> acc <> [(k, [x])]

-- | Apply 'selectByProximity' within each group of candidates that share the
-- same type (or, for types, the same kind), then take the union (de-duplicated
-- by 'Unique').
--
-- Grouping by type is what lets genuinely distinct overloads coexist across
-- sections: a concrete-typed binding only ever shadows another binding of the
-- /same/ type. Type-directed resolution ('choose') therefore still ranges over
-- every concrete overload regardless of where it is defined, while same-typed
-- bindings obey lexical scoping and resolve to the nearest enclosing section.
-- This is required by the standard library, whose comparison operators have
-- NUMBER\/STRING\/BOOLEAN\/MAYBE overloads spread across sibling subsections.
--
-- The cross-type proximity interaction needed by forward references (spec §5.3;
-- see 'resolveTerm'') is handled by the caller BEFORE this function, so this is
-- deliberately a straightforward per-type-group application of
-- 'selectByProximity'.
selectByProximityPerType
  :: forall k a. Eq k
  => NormalizedUri
  -> [NonEmpty Text]
  -> Map Unique [NonEmpty Text]
  -> [(k, Unique, a)]
  -> [a]
selectByProximityPerType curUri current paths cands =
  dedupByUnique kept
  where
    kept :: [(Unique, a)]
    kept =
      concatMap (\(_, g) -> selectByProximity curUri current paths [ (u, a) | (_, u, a) <- g ])
                (groupByKey (\(k, _, _) -> k) cands)

    dedupByUnique :: [(Unique, a)] -> [a]
    dedupByUnique = go Set.empty
      where
        go _    []            = []
        go seen ((u, a) : xs)
          | u `Set.member` seen = go seen xs
          | otherwise           = a : go (Set.insert u seen) xs

-- | Section proximity of a CURRENT-MODULE ancestor 'Unique'; 'Nothing' for
-- imports (a different module URI) and for off-ancestry (sibling\/cousin)
-- same-module candidates.
ancestorProximity :: NormalizedUri -> [NonEmpty Text] -> Map Unique [NonEmpty Text] -> Unique -> Maybe Int
ancestorProximity curUri current paths u
  | u.moduleUri /= curUri = Nothing
  | otherwise             = sectionProximity current (Map.findWithDefault [] u paths)

isTopLevelBindingInSection :: Unique -> Section Resolved -> Bool
isTopLevelBindingInSection u (MkSection _a  _mn _maka _ decls) = any (elem u . map getUnique . relevantResolveds) decls
  where
  relevantResolveds = \ case
    Declare _ (MkDeclare _ _ af _) -> appFormHeads af
    Decide _ (MkDecide _ _ af _) -> appFormHeads af
    Assume _ (MkAssume _ _ af _ _) -> appFormHeads af
    Directive _ _ -> []
    Import _ _ -> []
    Timezone _ _ -> []
    -- NOTE: Sections are a toplevel binding in the current section but can also contain further
    -- toplevel bindings
    --
    -- The section's own GIVEN is deliberately NOT collected here: a section
    -- binder is already present as the 0-ary ASSUME its GivenSig elaborates to
    -- (see 'L4.Desugar.desugarSectionGivens'), so adding the GivenSig would
    -- count the same binding twice.
    Section _ (MkSection _ mr maka _ decls') -> toResolved mr <> toResolved maka <> foldMap relevantResolveds decls'

resolveTerm' :: (TermKind -> Bool) -> Name -> Check (Resolved, Type' Resolved)
resolveTerm' p n = resolveTermFiltered p (const True) n pure

-- | Does an in-scope lexical local take absolute priority over a same-named
-- record selector \/ data constructor at this occurrence?
--
-- See the @candidates0@ filter in 'resolveTermFiltered' and the rationale on
-- 'resolveProjectionLabel'.
data LocalShadowing
  = LocalsShadowAll
    -- ^ ordinary occurrence: a local shadows every same-named binding.
  | LocalsSpareSelectors
    -- ^ projection-label occurrence (@base's l@): a local shadows same-named
    -- VALUE bindings, but selectors and constructors stay in the running.
  | LocalsSpareIfNotApplicable (Type' Resolved -> Bool)
    -- ^ the name heads an application (legalese\/l4-ide#1567; decided by Claude
    -- 2026-12-31, pending Meng's review). The predicate says whether a type could
    -- be a function's. An input or local whose own type is written, and is not a
    -- function's, is no candidate there, and every binding of the name from
    -- outside stays one, so that the choice is made by type. Any other input or
    -- local shadows as usual.

-- | Resolve the LABEL of a record projection @base's l@ (smucclaw\/l4-ide#930).
--
-- Identical to 'resolveTerm' except for 'LocalsSpareSelectors'. The label
-- position is the one place where an in-scope local of that name is definitely
-- not what the author meant: @'s@ desugars to an application of the label to
-- the base, so the label is always a function, and a local that happens to
-- share a field's name (the corpus house style threads a record as one @GIVEN@
-- parameter, and the clitic idiom names the parameter after the field) is not.
--
-- Why this is scoped to the label position rather than fixed once in
-- 'resolveTermFiltered' for every occurrence: sparing selectors\/constructors
-- everywhere makes a BARE occurrence of such a name ambiguous rather than
-- local, and that is a real regression — measured on this tree, it breaks
-- @jl4\/examples\/ok\/pattern-matching-wildcard-shadow.l4@ (a @WHEN active@
-- pattern binder against the same-typed @active@ constructor — same
-- 'typeKey', so type-direction cannot discriminate), @jl4\/experiments\/dogs.l4@
-- and @jl4\/experiments\/environmental-quality-review-act-7.l4@ (locals named
-- after computed selectors). Locals must keep winning absolutely at bare
-- occurrences; only the label position changes.
--
-- The price, stated because the corpus does not pay it and so no measurement
-- will surface it: a local that IS a function of the selector's exact type at
-- a label was previously resolved (to the local) and is now AMBIGUOUS —
-- @GIVEN amount IS A FUNCTION FROM Money TO NUMBER@ over a @Money@ with an
-- @amount@ field, at @m's amount@, has two candidates in one 'typeKey' group.
-- Accepted: that source is genuinely ambiguous. Recorded in
-- @specs\/done\/SECTION-LEXICAL-SCOPING-SPEC.md@ §12 FIX A′.
resolveProjectionLabel :: Name -> Check (Resolved, Type' Resolved)
resolveProjectionLabel n =
  resolveTermFilteredIn LocalsSpareSelectors (const True) (const True) n pure

-- | Continuation-passing overload resolution with a candidate pre-filter
-- (smucclaw\/l4-ide#929).
--
-- This is 'resolveTerm'' with two extra capabilities, both byte-neutral on
-- every program whose resolution behaviour they do not speed up:
--
--  1. A /viability/ predicate over each candidate's (fully substituted)
--     declared type. In the multi-candidate arm, candidates the predicate
--     rejects are dropped from the type-directed 'choose' fork. Callers must
--     only reject candidates that are DEFINITELY incompatible with the call
--     site (see 'appCandidateFilter' in "L4.TypeCheck"): sibling branches of
--     '<|>' start from the same entry state ('Alternative' above), so
--     removing a branch that can only fail cannot perturb any surviving
--     branch's minted uniques, bindings, or error chain. The 'ambiguousTerm'
--     fallback is still built from the UNFILTERED candidate list, so
--     ambiguity diagnostics enumerate every candidate exactly as before.
--
--  2. The rest of the caller's computation is passed in as a continuation
--     so that the fork can decide, per candidate and AFTER the continuation
--     has run, whether the fallback branch is reachable at all — see
--     'forkWithLazyFallback'. Passing @pure@ recovers the original
--     behaviour exactly: @(m1 '<|>' m2) '>>=' f@ distributes to
--     @(m1 '>>=' f) '<|>' (m2 '>>=' f)@ in this monad (bind concatenates
--     per-branch outcome lists in order), so threading the continuation
--     through the fork is observationally identical to sequencing after it.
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
resolveTermFiltered = resolveTermFilteredIn LocalsShadowAll

-- | 'resolveTermFiltered' with the local-shadowing policy made explicit; see
-- 'LocalShadowing' and 'resolveProjectionLabel'.
resolveTermFilteredIn
  :: LocalShadowing
  -> (TermKind -> Bool)
  -> (Type' Resolved -> Bool)
  -> Name
  -> ((Resolved, Type' Resolved) -> Check r)
  -> Check r
resolveTermFilteredIn shadowing p viab n kont = do
  options <- lookupRawNameInEnvironment (rawName n)
  -- Lexical scoping: among the viable candidates, prefer those defined in the
  -- nearest enclosing section (see 'selectByProximity'). Only fall through to
  -- type-directed 'choose'/ambiguity once proximity can no longer discriminate.
  current <- asks (.sectionStack)
  curUri  <- asks (.moduleUri)
  locals  <- asks (.localBindings)
  placeholders <- asks (.keptPlaceholders)
  paths <- use #sectionPaths
  viable <- catMaybes <$> traverse proc options
  -- In-scope lexical LOCAL bindings (function parameters, WHERE\/LET bindings,
  -- pattern variables) take ABSOLUTE priority over any section-, top-level- or
  -- import-defined binding of the same name. Without this, a parameter would be
  -- silently shadowed by an enclosing section binding (section proximity 0 wins
  -- over a local, which carries no section path). If any candidate is a local,
  -- restrict resolution to the locals before section-proximity ranking.
  --
  -- EXCEPT at a projection-label occurrence ('LocalsSpareSelectors',
  -- smucclaw\/l4-ide#930), where the restriction additionally keeps record
  -- selectors and data constructors: at the @l@ of @base's l@ a local can never
  -- be what the author meant, and dropping the selector there is what made
  -- @amount's amount@ resolve the label to the @GIVEN amount IS A Money@
  -- parameter and report \"trying to apply amount ... of type Money to 1
  -- argument\". See 'resolveProjectionLabel' for why this is NOT done at
  -- ordinary occurrences.
  --
  -- A name that an action's pattern kept as the placeholder of a refused
  -- argument ('keptPlaceholders') is not counted among the locals that start
  -- this restriction, but it stays among the candidates when the restriction
  -- applies: it competes, by type, with whatever the name resolves to without
  -- it, and so does not shadow a function that the rule applies.
  let localCandidates = [ c | c@(_, _, u, _, _) <- viable, u `Set.member` locals, not (u `Set.member` placeholders) ]
      localUniques = Set.fromList [ u | (_, _, u, _, _) <- localCandidates ]
      outsiders = [ c | c@(_, _, u, _, _) <- viable, not (u `Set.member` localUniques) ]
      isKept (_, isVal, u, _, _) = u `Set.member` locals || case shadowing of
        LocalsSpareSelectors -> not isVal
        _                    -> False
      candidates0
        | null localCandidates = viable
        -- The head of an application that no local of the name could be: every
        -- binding from outside is a candidate, and they are told apart by type.
        -- The test is on the type as recorded, not as resolved so far: a local
        -- with no GIVETH, an input with no type and a pattern variable are
        -- recorded as a bare variable, and that says "could be a function". What
        -- is resolved by now can depend on which definition is written first,
        -- and on which meaning of another name this branch has taken; what is
        -- written depends on neither.
        | LocalsSpareIfNotApplicable mayApply <- shadowing
        , not (null outsiders)
        , not (or [ mayApply t | (u, _, KnownTerm t _) <- options, u `Set.member` localUniques ])
        = outsiders
        | otherwise            = filter isKept viable
      -- FIX B (spec §5.3: proximity dominates type-direction). A same-module
      -- value binding whose type is still an unresolved 'InfVar' is a forward
      -- reference to a not-yet-inferred un-annotated DECIDE. Because it lands in
      -- a different 'typeKey' group than a same-named concrete ancestor, per-type
      -- grouping alone would never compare the two by proximity, yielding a
      -- spurious order-dependent ambiguity. So, up front: if the nearest
      -- current-module VALUE-binding ancestor is such a wildcard, it lexically
      -- shadows every strictly-farther current-module VALUE-binding ancestor of
      -- the same name, regardless of type.
      --
      -- We restrict this to VALUE bindings (Computable\/Local\/Assumed) on BOTH
      -- ends: record selectors and data constructors live in a separate
      -- (projection\/pattern) namespace and must never be shadowed by, nor act
      -- as, a same-named value forward reference — e.g. a @WHERE@ binding named
      -- like a field it projects. Imports (no ancestry proximity) are never
      -- shadowed here, preserving import\/local ambiguity (spec §5.5). A wildcard
      -- can only be a current-module forward reference (imports are already
      -- fully typed), so this never perturbs cross-module overloads.
      prox u = ancestorProximity curUri current paths u
      wildValueAncestorProx =
        case [ d | (k, isVal, u, _, _) <- candidates0
                 , isVal, isInfVarKey k, Just d <- [prox u] ] of
          [] -> Nothing
          ds -> Just (minimum ds)
      keepCand (_, isVal, u, _, _) =
        case (wildValueAncestorProx, prox u) of
          (Just w, Just d) | isVal -> d <= w
          _                        -> True
      -- FIX D — the other half of FIX B. A same-module VALUE binding that is
      -- OFF the ancestry (in a sibling or a descendant section) and whose type
      -- still contains an inference variable is a definition NOT YET INFERRED
      -- at this reference: in practice any same-named definition further down
      -- the file. Its 'typeKey' cannot be compared with the ancestor's, so it
      -- lands in a group of its own, where 'selectByProximity' finds no
      -- ancestor and falls back to the flat scope; it therefore survived
      -- beside a concrete ancestor and turned the ancestor's OWN reference
      -- into an ambiguity — one that depended on textual order, because the
      -- same rebinding placed ABOVE the reference is concrete by then, shares
      -- the ancestor's group, and is dropped by proximity as intended.
      --
      -- Such a candidate stays in the running — the flat fallback is what
      -- lets a differently-typed sibling overload be found by type-directed
      -- resolution (spec §3.3.4 step 4), and whether it is that or a
      -- same-typed rebinding cannot be known here — but the branch that
      -- chooses it is MARKED ('deferredChoices'), and at the forcing point
      -- 'prune' lets an unmarked success beat a marked one. So: if the
      -- ancestor's branch survives, the not-yet-inferred candidate was either
      -- a same-typed rebinding, shadowed by proximity (§5.3), or a
      -- differently-typed one the reference did not need; if the ancestor's
      -- branch fails (@big "hello"@ against an ancestor @big@ over NUMBER,
      -- @x PLUS 1@ against a STRING ancestor), the marked branch is the only
      -- success and is chosen exactly as the flat fallback always chose it.
      -- The decision is made at 'prune', not here, because type context can
      -- arrive after resolution — a bare variable's expected type, an
      -- application's result type — so no local test at this point can see
      -- whether the ancestor will survive. Dropping the candidate here was
      -- tried first and measured order-dependent (spec §12, FIX D). Imports
      -- are untouched (they carry no ancestry and are fully typed), as are
      -- selectors and constructors.
      --
      -- 'hasInfVarKey', not 'isInfVarKey': a function-shaped definition with a
      -- GIVEN but no GIVETH (the common L4 style) has key
      -- @TyKFun [NUMBER] (TyKInfVar _)@ until it is inferred, and the bare
      -- test missed it. FIX B keeps the bare test: it SHADOWS, and a nearer
      -- @Fun [STRING] _@ must not shadow a farther @Fun [NUMBER] BOOLEAN@
      -- that type-direction would have selected.
      hasValueAncestor =
        or [ isVal && isJust (prox u) | (_, isVal, u, _, _) <- candidates0 ]
      isDeferred (k, isVal, u) =
        isVal && hasInfVarKey k && u.moduleUri == curUri
          && isNothing (prox u) && hasValueAncestor
      markDeferred (t', act)
        = (t', modifying #deferredChoices (+ 1) >> act)
      candidates =
        [ (k, u, (deferred, (u, r), if deferred then markDeferred a else a))
        | (k, isVal, u, r, a) <- filter keepCand candidates0
        , let deferred = isDeferred (k, isVal, u) ]
  -- Where the name is applied and an input or local of no written type keeps
  -- it from a meaning outside the rule that could be applied, say so for the
  -- end of the check ('keptNames'). This reads what was decided above and
  -- decides nothing.
  case shadowing of
    LocalsSpareIfNotApplicable mayApply
      | let kept = [ (u, t) | (u, _, KnownTerm t _) <- options, u `Set.member` localUniques, mayApply t ]
      , not (null kept)
      , all (unwritten . snd) kept
      , let others = [ (u, r) | (_, _, u, r, (t', _)) <- outsiders
                              , not (u `Set.member` locals), mayApply t', viab t' ]
      , not (null others)
      , Just range <- rangeOf n
      -> modifying' #keptNames $ Map.insertWith bothKept (range, rawName n)
           (MkKeptName n (Set.fromList (map fst kept)) (Map.fromList others))
    _ -> pure ()
  skipD <- asks (.skipDeferred)
  case selectByProximityPerType curUri current paths candidates of
    [] -> do
      v <- fresh (rawName n)
      n' <- setAnnResolvedType v Nothing n
      rn <- outOfScopeTerm n' v
      kont (rn, v)
    [(_deferred, _, (_t, x))] -> x >>= kont
    flagged -> do
      ctx <- asks (.errorContext)
      let
        xs = [ (d, a) | (d, _, a) <- flagged ]
        xs' = map snd xs
        running = [ (d, o, a) | (d, o, a@(t', _)) <- flagged, viab t' ]
        keptF = [ (d, a) | (d, _, a) <- running ]
        -- A built-in name that another module also gives a meaning: each
        -- branch notes which it took, and 'prune' prefers the built-in one
        -- where nothing says the operands are what the other takes.
        isBuiltin u = u.moduleUri == builtinUri
        isLibrary u = not (isBuiltin u) && u.moduleUri /= curUri
        rivalTypes = [ t' | (_, (u, _), (t', _)) <- running, isLibrary u ]
        defaultable =
          not (null rivalTypes) && any (\ (_, (u, _), _) -> isBuiltin u) running
        noted (_, (u, _), (t', x))
          | not defaultable = (t', x)
          | isLibrary u = (t', modifying #libraryChoices (operatorSite ctx :) >> x)
          | isBuiltin u = (t', takeBuiltin x)
          | otherwise = (t', x)
        takeBuiltin x = do
          (rn, pt) <- x
          pt' <- case pt of
            Forall _ ns body -> do
              sub <- traverse
                (\ q -> let (u, o) = getUniqueName q in (u,) <$> fresh (rawName o))
                ns
              pure (substituteType (Map.fromList sub) body)
            _ -> pure pt
          case pt' of
            Fun _ params _ ->
              modifying #builtinChoices
                (MkBuiltinChoice
                  { used = n
                  , candidates =
                      [ (sectionQualifiedWith paths r, t') | (_, (_, r), (t', _)) <- flagged ]
                  , operands = [ t' | MkOptionallyNamedType _ _ t' <- params ]
                  , rivals = rivalTypes
                  , at = ctx
                  , decided = False
                  } :)
            _ -> pure ()
          pure (rn, pt')
        keptT = map noted running
        kept0 = map snd keptT
        -- Several candidates remain in the running: remember, on each branch,
        -- which one it chose and what the others were, so that a named site can
        -- see whether its callee is an overload ('overloadedCallees'). A single
        -- survivor is no overload. Which of the others count as rivals is the
        -- site's to say, not this function's: it knows the inputs it names.
        kept
          | length kept0 > 1 = zipWith markOverloaded [0 :: Int ..] keptT
          | otherwise        = kept0
        -- The branches that run. In the first try of 'pruneAvoidingDeferred'
        -- the branches that took a binding not yet inferred, off the
        -- ancestry, are left out as long as another branch is left: every
        -- one of them runs the rest of the check, and a name that a dozen
        -- later sections bind again made that a dozen runs for each use of
        -- the name, to the power of the uses. They are left out only here,
        -- after 'kept' has been made from all of them, so that the others
        -- are marked as overloads as before.
        runs
          | skipD, any (not . fst) keptF = [ k | (k, (d, _)) <- zip kept keptF, not d ]
          | otherwise                    = kept
        markOverloaded i (_, cand) = do
          chosen@(rn, _) <- cand
          modifying #overloadedCallees
            (Map.insert (getUnique rn) [ t' | (j, (t', _)) <- zip [0 :: Int ..] keptT, j /= i ])
          pure chosen
        fallback = do
          v <- fresh (rawName n)
          n' <- setAnnResolvedType v Nothing n
          ys <- sequenceA (snd <$> xs')
          rn <- ambiguousTerm n' ys
          pure (rn, v)
      forkWithLazyFallback runs fallback kont
  where
    -- A type that is not written is recorded as a bare variable.
    unwritten = \ case
      Forall _ _ t -> unwritten t
      InfVar {}    -> True
      _            -> False
    bothKept new old =
      MkKeptName old.written (old.keepers <> new.keepers) (old.others <> new.others)

    -- Group by the declared type (via its annotation-insensitive 'typeKey') so
    -- that same-typed bindings shadow lexically while distinct overloads remain
    -- visible for type-directed resolution. We apply the current substitution
    -- first so that inference variables introduced during signature scanning are
    -- resolved to concrete types before we compare them. The 'Bool' records
    -- whether this is a value binding (as opposed to a selector\/constructor),
    -- which governs forward-reference shadowing (see above). The fully
    -- substituted type is returned alongside each candidate's action so that
    -- the viability pre-filter can inspect it without re-running 'applySubst'.
    proc :: (Unique, Name, CheckEntity) -> Check (Maybe (TypeKey, Bool, Unique, Resolved, (Type' Resolved, Check (Resolved, Type' Resolved))))
    proc (u, o, KnownTerm t tk) | p tk = do
      t' <- applySubst t
      pure $ Just . (typeKey t', isValueBinding tk, u, Ref n u o,) . (t',) $ do
        n' <-  setAnnResolvedType t (Just tk) n
        pure (Ref n' u o, t)
    proc _                             = pure Nothing

-- | Fork over the (pre-filtered) overload candidates, appending the
-- 'ambiguousTerm' fallback branch only when it is observable.
--
-- Today's shape @('choose' xs '<|>' fallback) '>>=' kont@ runs the fallback
-- branch unconditionally, and the fallback re-checks every argument of the
-- application against fresh inference variables ('matchFunTy''s 'InfVar'
-- case), which — combined with the per-candidate argument re-checking — is
-- what makes overloaded-operator chains exponential (#929). But the fallback
-- branch's outcomes are only ever /surfaced/ when the candidates produce
-- zero successes ('prune'\/'softprune' surface the LAST failure candidate,
-- which is fallback-derived) or two or more successes ('prune' surfaces the
-- curated ambiguity error, again fallback-derived, and 'softprune' passes
-- the whole list upward). With EXACTLY ONE success, every consumer discards
-- the failure candidates: 'softprune'\/'prune' keep only the success, and
-- 'orElse'\/'orElseKeepAll' pass through a candidate set whose failures are
-- likewise never surfaced downstream (a failure's error chain is permanent,
-- so no continuation can promote it to a success, and fallback-derived
-- outcomes always sit after candidate-derived ones, so a candidate failure
-- is never the surfaced last element). The fallback branch always fails (it
-- 'addError's before doing anything else), so it can never change the
-- success count. Skipping it in the one-success case is therefore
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
-- The one-success test must run AFTER the caller's continuation (the
-- candidate branches can still fail inside 'matchFunTy'), which is why this
-- takes the continuation explicitly rather than composing with '>>='. It is
-- also only sound because nothing that can fail runs between the end of the
-- continuation and the 'softprune' of 'L4.TypeCheck.inferExpr', the one
-- place the continuation-taking caller is reached from.
--
-- A success is a VIABLE candidate ('viableCandidate'): one that carries only
-- warnings or hints is a success, as it is for 'prune', 'softprune' and
-- 'orElse', which is what the "every consumer" argument above is about. A
-- test that counted only candidates with no diagnostic at all (@Plain@) kept
-- the fallback whenever the one success carried a warning, such as a CONSIDER
-- that misses a constructor or repeats one, and the fallback re-checks the
-- arguments against fresh variables, each of which can fork again: a chain of
-- n operands one of which carried a warning cost 2^n.
forkWithLazyFallback :: forall a r. [Check a] -> Check a -> (a -> Check r) -> Check r
forkWithLazyFallback cands fallback kont =
  MkCheck $ \ path e s ->
    let
      -- Counted relative to the state at the fork ('fromEntry').
      ks = runCheck (choose cands >>= kont) e (fromEntry s)
    in
      backToEntry s $ case sum (map outcomeWeight ks) of
        1 -> ks
        _ -> ks ++ runOn path e (fromEntry s) (fallback >>= kont)

-- | Whether a 'TermKind' names a value in the ordinary term namespace (as
-- opposed to a record selector or data constructor, which are reached through
-- projection\/pattern syntax). Only value bindings participate in
-- forward-reference lexical shadowing (see 'resolveTerm'').
isValueBinding :: TermKind -> Bool
isValueBinding = \ case
  Computable       -> True
  Local            -> True
  Assumed          -> True
  Selector         -> False
  ComputedSelector -> False
  Constructor      -> False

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
--
-- One miss is no fault of the checker: the type variable of a rule that says
-- @IS A TYPE@, met outside that rule, in the type of another rule that left a
-- type out and was fixed to it by a use inside the rule ('rulesNaming'). It is
-- reported there, where it is met, as 'UntypedRuleBoundToTypeVariable' naming
-- that rule, or, where the rule that says @IS A TYPE@ left a type out itself,
-- not again: 'RuleLeavesTypesOut' has refused it where it is written.
getEntityInfo :: Resolved -> Check (Maybe CheckEntity)
getEntityInfo r = do
  ei <- asks (.entityInfo)
  case Map.lookup (getUnique r) ei of
    Just (_n, ce) -> pure (Just ce)
    Nothing
      | isOutOfScope r -> pure Nothing
      | otherwise      -> do
          (ordinary, owner) <- rulesNaming r
          case ordinary of
            _ : _ -> addError (UntypedRuleBoundToTypeVariable ordinary r)
            -- A rule that says @IS A TYPE@ and left a type out had that type
            -- fixed to its own type variable, which the call it is met at does
            -- not instantiate. The rule is refused where it is written
            -- ('RuleLeavesTypesOut'), and that says what to do.
            []
              | owner     -> pure ()
              | otherwise -> addError (MissingEntityInfo r)
          pure Nothing

-- | The rules in scope whose type, as the check has settled it, names this type
-- variable although it is out of scope, and so cannot be instantiated: a type
-- written for a rule that was settled to it, through an inference variable
-- ('substituteInfVars'). Two kinds, which the answer keeps apart: ordinary rules
-- that left a type out and had it fixed by their use inside a rule that says
-- @IS A TYPE@, directly or through another rule (ordered by where each is
-- written, each with whether it is an @ASSUME@ of this module), and whether any
-- rule that says @IS A TYPE@ itself did, which is the rule that declares the
-- variable.
--
-- The variable counts only if some rule in scope binds it in its own type
-- ('Forall'): that is what makes it a type variable that went out of scope.
-- Any other name that is missing is a fault of the checker, and the answer is
-- empty, so that it is reported as one.
--
-- A type variable a rule writes in its own signature is not a leak, and a
-- fully written rule has no inference variable to carry one. Run only where
-- 'getEntityInfo' would otherwise report an internal fault, so it costs nothing
-- on a check that passes.
rulesNaming :: Resolved -> Check ([(Resolved, Bool)], Bool)
rulesNaming r = do
  ei <- asks (.entityInfo)
  sigs <- asks (.functionTypeSigs)
  s  <- use #substitution
  let u = getUnique r
      -- any occurrence of the variable, under whatever quantifier
      anywhere = \ case
        Type _        -> False
        TyApp _ n ts  -> getUnique n == u || any anywhere ts
        Fun _ onts t  -> any (\ (MkOptionallyNamedType _ _ ty) -> anywhere ty) onts || anywhere t
        Forall _ _ t  -> anywhere t
        InfVar {}     -> False
      -- as written: free, or carried in by an inference variable
      leaks = \ case
        Type _        -> False
        TyApp _ n ts  -> getUnique n == u || any leaks ts
        Fun _ onts t  -> any (\ (MkOptionallyNamedType _ _ ty) -> leaks ty) onts || leaks t
        Forall _ ns t
          | u `elem` map getUnique ns -> leaksBound t
          | otherwise                 -> leaks t
        InfVar _ _ i  -> maybe False (anywhere . substituteInfVars s) (Map.lookup i s)
      -- under a quantifier that binds the variable, only an inference variable leaks it
      leaksBound = \ case
        Type _        -> False
        TyApp _ _ ts  -> any leaksBound ts
        Fun _ onts t  -> any (\ (MkOptionallyNamedType _ _ ty) -> leaksBound ty) onts || leaksBound t
        Forall _ _ t  -> leaksBound t
        InfVar _ _ i  -> maybe False (anywhere . substituteInfVars s) (Map.lookup i s)
      binds = \ case
        Forall _ ns _ -> u `elem` map getUnique ns
        _             -> False
      declared = or [ binds ty | (_, KnownTerm ty _) <- Map.elems ei ]
      -- the module's own written @ASSUME@s, which are asked for a type, not a GIVETH
      assumes = Set.fromList
        [ getUnique n
        | sig <- Map.elems sigs
        , Just (TypeInfo _ (Just Assumed)) <- [Optics.view annInfo sig.anno]
        , MkAppForm _ n _ _ <- [sig.rappForm]
        ]
      named =
        [ (k, n, ty)
        | declared
        , (k, (n, KnownTerm ty Computable)) <- Map.toList ei
        , leaks ty
        ]
  pure
    ( [ (rule, getUnique rule `Set.member` assumes)
      | (_, rule) <- List.sortOn fst [ (rangeOf n, Def k n) | (k, n, ty) <- named, not (binds ty) ] ]
    , any (\ (_, _, ty) -> binds ty) named
    )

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
-- level, peak at 390 MB. Kept, it is shared.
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
-- substitution, applied before it is moved.
instance ApplySubst (Expr Resolved) where
  applySubst = traverseOf (gplate @(Type' Resolved)) applySubst

-- | Checks that two resolved names refer to the same unique.
ensureSameRef :: Resolved -> Resolved -> Check Bool
ensureSameRef r1 r2 =
  pure (getUnique r1 == getUnique r2)

optionallyNamedTypeType :: OptionallyNamedType n -> Type' n
optionallyNamedTypeType (MkOptionallyNamedType _ _ t) = t

-- | Run a sub-search that decides from the whole set of its outcomes
-- ('orElse', 'orElseKeepAll', 'speculate', 'L4.TypeCheck.quietly',
-- 'L4.TypeCheck.speculatively') as the whole search, with the branches that
-- 'pruneAvoidingDeferred' leaves out of its first try. 'orElse',
-- 'orElseKeepAll' and 'speculate' ask first whether the sub-search has a success
-- without them ('firstTry'), which settles it. What these read of
-- their outcomes is not only the outcomes without a marked choice: a first
-- alternative that succeeds only through a binding not yet inferred is
-- still a success, and an answer that is a boolean or a diagnostic is not
-- one of the 'deferredChoices' the first try counts.
fullSearch :: Check a -> Check a
fullSearch = local \ env -> env { skipDeferred = False }

-- | Did this outcome choose a binding that is not yet inferred and lies off
-- the ancestry, since the search started from @s0@ (spec §12, FIX D;
-- 'resolveTermFilteredIn')?
markedSince :: CheckState -> (With CheckErrorWithContext a, CheckState) -> Bool
markedSince s0 (_, st) = st.deferredChoices > s0.deferredChoices

-- | A success that took no such choice.
unmarkedSuccess :: CheckState -> (With CheckErrorWithContext a, CheckState) -> Bool
unmarkedSuccess s0 c = viableCandidate (fst c) && not (markedSince s0 c)

-- | The outcomes of a sub-search that is asked first for a success that took no
-- binding not yet inferred. In the first try of 'pruneAvoidingDeferred' the
-- branches that take one are left out here too: every other outcome is in the
-- whole search as it is here, so if there is such a success among them the answer
-- is the same, and what the left-out branches would have added is a success that
-- loses to it. Only without one is the whole search run.
firstTry
  :: CheckState -> [(With CheckErrorWithContext a, CheckState)] -> CheckEnv
  -> [(With CheckErrorWithContext a, CheckState)] -> [(With CheckErrorWithContext a, CheckState)]
firstTry s quick e whole
  | e.skipDeferred, any (unmarkedSuccess s) quick = quick
  | otherwise = whole

-- | Biased choice. Only takes the second option if the first fails, or
-- succeeds only through a binding not yet inferred and the second does
-- not.
--
orElse :: Check a -> Check a -> Check a
orElse m1 m2 = do
  MkCheck $ \ path e s ->
    let
      candidates = firstTry s (runCheck m1 e s) e (runCheck (fullSearch m1) e s)
    in
      case filter (viableCandidate . fst) candidates of
        [] -> runOn path e s m2
        xs
          | any (not . markedSince s) xs -> xs
          -- The first computation succeeds only through a binding not yet
          -- inferred, off the ancestry ('deferredChoices'), which loses to a
          -- success that took none (spec §12, FIX D: it never out-competes an
          -- ancestor whose own branch type-checks). The second computation is
          -- such a success if it has one; if not, the first stands.
          | otherwise ->
              let other = runCheck m2 e s
              in if any (unmarkedSuccess s) other then other else xs

-- | Like 'orElse', but when the first computation has at least one success,
-- return its ENTIRE candidate set — successes and error candidates alike —
-- rather than only the successes. The error candidates matter downstream:
-- 'prune' surfaces e.g. @ambiguousTerm@'s curated error when multiple
-- successes coexist, and filtering to successes-only would degrade that to
-- an internal ambiguity error. Use this variant when wrapping a computation
-- that already carries its own ambiguity reporting (e.g. whole-application
-- inference); with at least one success it is observationally identity.
--
-- A success is a viable candidate ('viableCandidate'), as it is for 'orElse':
-- one that carries only a warning counts. Judging it by whether it carries
-- any diagnostic at all discarded the first computation, with its warning,
-- for the second.
orElseKeepAll :: Check a -> Check a -> Check a
orElseKeepAll m1 m2 = do
  MkCheck $ \ _ e s ->
    let
      candidates = firstTry s (runCheck m1 e s) e (runCheck (fullSearch m1) e s)
    in
      if any (unmarkedSuccess s) candidates
        then candidates
        else
          let other = runCheck m2 e s
          in if any (viableCandidate . fst) candidates
               -- successes of the first computation that all took a binding
               -- not yet inferred lose to one of the second that took none
               -- (see 'orElse')
               then (if any (unmarkedSuccess s) other then other else candidates)
               else other

-- | Would the computation come out 'True' on some branch that reports no error?
--
-- It is run from the current state and then forgotten: whatever the branches
-- unified, minted or reported never reaches the caller's search, and exactly
-- one outcome comes back, in the state the caller had. This is for asking
-- whether something WOULD fit. 'orElse' is for keeping the first computation
-- that does.
--
-- A success through a binding of a later section that is not inferred yet counts
-- here, as it does for 'prune' when it is the only success: the section's own
-- binding may fit nothing (the flat fallback of spec §12, FIX D). Counting it
-- where an unmarked success is also asked about is 'speculateOwn''s.
speculate :: Check Bool -> Check Bool
speculate m = MkCheck $ \ _ e s ->
  let says = or . map fits
      fits (w, _) = viableCandidate w && snd (runWith w)
  in [ ( Plain ((e.skipDeferred && says (runCheck m e s)) || says (runCheck (fullSearch m) e s)) , s) ]

-- | 'speculate', but counting only a success that took no binding not yet
-- inferred, off the ancestry ('markedSince'): would it fit through what the
-- site's own section binds? For a choice between readings of one site where
-- one reading fits so and another only through a later section's binding, the
-- first is the one (legalese/l4-ide#1339; spec §12, FIX D: it never
-- out-competes an ancestor). Where no reading fits so, ask again with
-- 'speculate'.
speculateOwn :: Check Bool -> Check Bool
speculateOwn m = MkCheck $ \ _ e s ->
  [ ( Plain (or [ b | c@(w, _) <- runCheck m e s, unmarkedSuccess s c, let (_, b) = runWith w ])
    , s
    )
  ]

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
  MkCheck $ \ path e s ->
    concatMap
      (\ (w, s') ->
        if viableCandidate w
          then distributeWith (fmap (\ a -> runOn path e s' (k a *> pure a)) w)
          else [(w, s')])
      (runOn path e s m)

-- | Run the computation, then, along each outcome of it that reports a
-- diagnostic the predicate picks out, replace that outcome's result with what
-- the follow-up makes of it. The diagnostics stay: the follow-up changes what
-- the outcome says to the code that reads it, never whether it reports them.
--
-- Like 'afterIfClean', the test sees what the computation itself reports.
afterIfReported :: (CheckError -> Bool) -> Check a -> (a -> Check a) -> Check a
afterIfReported picks m k =
  MkCheck $ \ path e s ->
    concatMap
      (\ (w, s') ->
        if any (\ (MkCheckErrorWithContext x _) -> picks x) (fst (runWith w))
          then distributeWith (fmap (\ a -> runOn path e s' (k a)) w)
          else [(w, s')])
      (runOn path e s m)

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
  MkCheck $ \ _ env s0 ->
    let
      -- A plural outcome ('mergeAlike') is read as the two it stands for,
      -- counted relative to the state the prune was entered with
      -- ('fromEntry').
      candidates :: [(With CheckErrorWithContext a, CheckState)]
      candidates = expandPlural (runCheck m env (fromEntry s0) { builtinChoices = [], libraryChoices = [] })

      -- Lexical scoping across a forward reference (spec §12, FIX D). A
      -- branch that resolved a name to a not-yet-inferred binding OFF its
      -- section ancestry, although a binding ON the ancestry existed, carries
      -- a higher 'deferredChoices' than a branch that took the ancestor. When
      -- several branches are viable and exactly one made the fewest such
      -- choices, that one wins: the ancestor shadows the rebinding, just as it
      -- would had the rebinding been placed above the reference and grouped
      -- by its (then known) type. Ties, and outcomes that made no such
      -- choice at all, fall through to the ordinary rule, so a program with
      -- no such forward reference is handled byte-for-byte as before.
      viable = filter (viableCandidate . fst) candidates
      leastDeferred = case viable of
        _ : _ : _ ->
          let least = minimum [ st.deferredChoices | (_, st) <- viable ]
          in case [ c | c@(_, st) <- viable, st.deferredChoices == least ] of
               [c] -> Just c
               cs  -> preferBuiltin cs
        _ -> Nothing

      -- A built-in name that another module also gives a meaning
      -- (legalese/l4-ide#1526): of the outcomes left, the one that gave the
      -- fewest names the other meaning, if exactly one did and none of the
      -- built-in meanings it took shares an input type with another meaning
      -- ('reachesRival'). Where one does, both stand and the name is ambiguous.
      preferBuiltin cs =
        let fewest = minimum [ length st.libraryChoices | (_, st) <- cs ]
            taken = Set.fromList [ p | (_, st) <- cs, p <- st.libraryChoices ]
            contested c = c { decided = c.decided || operatorSite c.at `Set.member` taken }
        in case [ c | c@(_, st) <- cs, length st.libraryChoices == fewest ] of
             [(w, st)]
               | not (any (reachesRival env.entityInfo st.substitution) st.builtinChoices) ->
                   Just (w, st { defaultedBuiltins = map contested st.builtinChoices <> st.defaultedBuiltins })
             _ -> Nothing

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
      -- declaration with none. (main 61c16b618.)
      map (\ (w, st) -> (w, st
        { plural = s0.plural
        , builtinChoices = s0.builtinChoices
        , libraryChoices = st.libraryChoices <> s0.libraryChoices
        })) $
        case leastDeferred of
          Just c  -> [c]
          Nothing -> proc candidates

-- | 'prune' for the check of one top-level declaration or directive, which
-- tries it first without the branches that resolve a name to a binding the
-- checker has not inferred yet ('resolveTermFilteredIn', FIX D), and runs it
-- again with them only if that try does not come out as one answer without an
-- error.
--
-- What FIX D leaves in the running is, for each use of a name, one branch per
-- same-named binding in a later section (a section's @GIVEN@ is elaborated to
-- a 0-ary @ASSUME@ whose type is not known until that @ASSUME@ is inferred,
-- which is after every use above it). Every branch runs the rest of the
-- check, and each of them binds a variable of its own, so the outcomes are
-- told apart and none is merged ('mergeAlike'): with five sections that bind
-- @a@ and @b@, an assertion of four conditions was 22 GB of allocation, and
-- each further condition ten times that (legalese/l4-ide#1335). With the
-- later bindings in a section ABOVE the use, the same check is 13 MB.
--
-- The answer of the first try is the answer 'prune' would have given. A
-- path that took one of the left-out branches has made at least one
-- 'deferredChoices' more than a path that made none, and 'prune' chooses by
-- the fewest of them when exactly one path has the fewest ('leastDeferred');
-- the first try keeps every path that made none, in the states it has in the
-- whole search, because the branches start from the state at the fork and do
-- not see each other. So where the first try has one answer without an error,
-- and that answer made no such choice, that path is the only one without one,
-- and it is the one 'prune' picks from the whole search. Where there is no
-- such answer (the ancestor does not fit the use: the case that FIX D exists
-- for; or two answers that cannot be told apart, an ambiguity, whose report
-- names the last outcome of the whole search; or an answer that took a
-- left-out branch because no other was left at some use), the whole search is
-- run.
--
-- That is so for the paths of a fork. A sub-search that decides from the whole
-- set of its outcomes does not keep to it: 'orElse' and 'orElseKeepAll' take
-- the second alternative if the first has no success, and a first alternative
-- that succeeds only through a binding not yet inferred is a success;
-- 'speculate', 'L4.TypeCheck.speculatively' and 'L4.TypeCheck.quietly' hand on
-- a boolean, a diagnostic or a value of the whole set, and restore the state
-- they counted 'deferredChoices' in. They run the sub-search as the whole
-- search ('fullSearch'), or as it is where that has a success that made no such
-- choice already, which the whole search would pick too ('firstTry'), so that
-- what they hand on is not decided by the first try. What 'orElse', 'orElseKeepAll' and 'L4.TypeCheck.speculatively'
-- hand on takes the mark of a marked choice into account (legalese/l4-ide#1339):
-- a success of the second alternative that took no such choice beats a
-- success of the first that took one, and each outcome of a speculation keeps
-- its count. 'speculate' still counts a success through a marked choice, which
-- is the only one when the section's own binding fits nothing; the trace start
-- asks 'speculateOwn' first. 'L4.TypeCheck.quietly' reads patterns, whose
-- names are constructors, which are never marked.
--
-- Only where there is something to leave out: a module in which no name
-- bound in a section has another binding of the same spelling in the module
-- is checked by 'prune' alone, as before.
pruneAvoidingDeferred :: forall a. Check a -> Check a
pruneAvoidingDeferred m = do
  possible <- deferralPossible
  if not possible
    then prune m
    else MkCheck $ \ _ env s0 ->
      case runCheck (prune m) env { skipDeferred = True } s0 of
        r@[(w, st)] | viableCandidate w, st.deferredChoices == s0.deferredChoices -> r
        _ -> runCheck (prune m) env s0

-- | Does the module have a name bound in a section, and bound again anywhere
-- else in the module? Only then can 'resolveTermFilteredIn' have a branch to
-- leave out, so only then does 'pruneAvoidingDeferred' try twice. Looks at the
-- names bound in the module's sections, not at everything in scope.
deferralPossible :: Check Bool
deferralPossible = do
  env   <- asks (.environment)
  info  <- asks (.entityInfo)
  uri   <- asks (.moduleUri)
  paths <- use #sectionPaths
  memo  <- use #deferralMemo
  let here u = u.moduleUri == uri
      -- an entity is registered under its unqualified spelling and under each
      -- section-qualified one, and its entry in 'entityInfo' is the last of them
      plain = \ case
        QualifiedName _ t -> NormalName t
        other             -> other
      repeated u = case Map.lookup u info of
        Just (o, _) -> length (filter here (Map.findWithDefault [] (plain (rawName o)) env)) >= 2
        Nothing     -> False
      key = (Map.size paths, Map.size info)
  case memo of
    Just (k, answer) | k == key -> pure answer
    _ -> do
      -- every name of the module is registered before its first rule is
      -- checked, so this runs once; it looks at each name bound in a section
      let answer = any repeated (filter here (Map.keys paths))
      modifying' #deferralMemo (const (Just (key, answer)))
      pure answer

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
-- of them runs the rest of the enclosing expression. A chain of n such names
-- cost two, or as many as the name has meanings that check, to the power n; and
-- all of those paths are thrown away at the end, where 'prune' reads two or more
-- viable outcomes as an ambiguity and shows the LAST outcome, which none of them
-- is.
softpruneAlike :: forall a k. Ord k => (a -> k) -> Check a -> Check a
softpruneAlike key = softpruneWith (mergeAlike (Just . key))

-- | Run as one the outcomes that nothing after this can tell apart
-- ('mergeAlike'), given the key of a value, if it has one, and drop no other
-- outcome than the spent failures ('withoutSpent'): for a part of a rule that is
-- not an expression and had no 'softprune' around it.
alikeAsOne :: forall a k. Ord k => (a -> Maybe k) -> Check a -> Check a
alikeAsOne key m =
  MkCheck $ \ _ env st ->
    backToEntry st (mergeAlike key st (withoutSpent (runCheck m env (fromEntry st))))

softpruneWith
  :: forall a. (CheckState -> [(With CheckErrorWithContext a, CheckState)] -> [(With CheckErrorWithContext a, CheckState)])
  -> Check a -> Check a
softpruneWith merge m =
  MkCheck $ \ _ env st ->
    let
      -- Counted relative to the state the softprune was entered with
      -- ('fromEntry').
      candidates :: [(With CheckErrorWithContext a, CheckState)]
      candidates = runCheck m env (fromEntry st)
    in
      -- The failures before the first viable outcome are dropped, as is every
      -- failure when exactly one viable outcome (counting a plural one as
      -- two) follows; with none, the last failure is kept. With several, so
      -- is every failure but the one that ends the list, if one does.
      backToEntry st $ case dropWhile ((== 0) . outcomeWeight) candidates of
        [] -> case candidates of
                [] -> []
                _  -> [last candidates]
        a : rest
          | outcomeWeight a >= 2 || any ((> 0) . outcomeWeight) rest -> merge st (withoutSpent candidates)
          | otherwise -> [a]

-- | Without the failures that are followed by a failure at the end of the list:
-- nothing shows them (Note [A path that has failed]).
withoutSpent :: [(With CheckErrorWithContext a, CheckState)] -> [(With CheckErrorWithContext a, CheckState)]
withoutSpent outcomes = case reverse outcomes of
  final : before | not (viableCandidate (fst final)) -> reverse (final : filter (viableCandidate . fst) before)
  _ -> outcomes

-- | Run each group of outcomes that nothing after the 'softprune' can tell
-- apart as one.
--
-- What a check passes on to what follows it is the substitution on the
-- inference variables that already existed when it began, a few counters, and
-- the value it returns. Two outcomes alike in those are not told apart by
-- anything after them: what follows runs the same on both. That holds only
-- as far as what follows reads these and nothing else, and it has been found
-- wrong once, so the places that read more are listed here:
--
-- * The editor's maps ('infoMap' and the like) differ, and are not read by the
--   checker. The keys of 'sectionPaths' and the unique supply differ, and are
--   only ever looked up for names in scope, which the two outcomes share.
--
-- * The value is not only embedded in a larger expression. The body of a
--   nullary @DECIDE@ is recorded in 'CheckState.constBodies', and
--   'L4.TypeCheck.performerOfExpr' reads it back, by name, to find the
--   actor of an action. A @WHERE@ local is checked while the rest of its
--   definition, which reads it, is still part of the search, so two readings
--   of an overloaded name that look alike must not be merged if that reader
--   would tell them apart. The key of a value ('L4.TypeCheck.headKey') is made
--   of what that reader looks at of a body, down to the 'Unique's of a bare
--   name and of the arguments of an application; the callee of a call is not
--   in it, so two overloads that agree on every argument are merged. An outcome
--   that recorded a body since the check began is never merged ('stateKey'),
--   whatever the body is.
--
-- * The callers that read the head of the value call 'L4.TypeCheck.checkExprExact',
--   which never merges.
--
-- * Viable outcomes alike are replaced by the first of them, marked plural
--   ('CheckState.plural'), which every count of viable outcomes reads as two.
--   Both go on to succeed or both go on to fail, and a name with two meanings
--   that both check is ambiguous, in one way, however many of its uses follow.
--
-- * The failures but the last are gone before this ('withoutSpent').
--
-- Classes are made by what the outcomes DO, never by what they say: an
-- outcome that carries a warning and one that carries none are alike if they
-- leave the same substitution.
--
-- Nothing is merged unless the LAST outcome is a failure. A fork with two or
-- more viable outcomes always ends with its fallback, a failure, and then what
-- 'prune' shows for an ambiguity is the last outcome of the whole search, which
-- merging leaves where it was. A list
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
  => (a -> Maybe k)
  -> CheckState
  -> [(With CheckErrorWithContext a, CheckState)]
  -> [(With CheckErrorWithContext a, CheckState)]
mergeAlike valueKey s0 outcomes = case reverse outcomes of
  final : before
    | viableCandidate (fst final) || all ((== 1) . length) classes -> outcomes
    | otherwise ->
        [ (w, if plural' then st { plural = True } else st)
        | (i, (w, st)) <- indexed
        , Just plural' <- [Map.lookup i kept]
        ] <> [final]
    where
      -- the final failure is not looked into: it may be the rest of the check
      indexed = zip [0 :: Int ..] (reverse before)

      -- The members of each class, the latest first. An outcome with no key is in
      -- a class of its own.
      classes :: Map (Either Int (k, StateKey)) [Int]
      classes = foldl' classify Map.empty indexed

      -- The outcome that stands for each class, the first of it, and whether it
      -- is plural.
      kept :: Map Int Bool
      kept = Map.fromList [ (List.last (m : ms), not (null ms)) | m : ms <- Map.elems classes ]
  [] -> []
  where
    classify acc (i, (w, st)) =
      let key = maybe (Left i) Right ((,) <$> valueKey (snd (runWith w)) <*> stateKey s0 st)
      in Map.insertWith (<>) key [i] acc

-- | What the check passes on to what follows it, as a key: two outcomes of one
-- search that started from the state @s0@ and have the same key, both viable,
-- leave it alike in everything the check passes on
-- ('mergeAlike'): the counters, and the substitution on the inference
-- variables that existed in @s0@. The latter is the types the substitution
-- makes of the variables the outcome bound, and an outcome that bound one to a
-- type that holds a variable made since has no key, because there is no telling
-- whether two outcomes made the same one. Nor has an outcome that recorded a
-- body in 'CheckState.constBodies' since @s0@: the bodies are what a later
-- reader follows, and the sizes of the maps cannot say they are the same ones.
-- Nor has one that added a name to 'CheckState.sectionPaths', for the same
-- reason, although no reader that could tell two outcomes apart has been
-- found. In doubt there is no key, and the outcome is kept as it was.
data StateKey = MkStateKey
  { choices :: !Int
  , bound   :: [(Int, TypeKey)]
  }
  deriving stock (Eq, Ord)

stateKey :: CheckState -> CheckState -> Maybe StateKey
stateKey s0 s
  | s.bindLogLen < s0.bindLogLen                         = Nothing
  | Map.size s.constBodies /= Map.size s0.constBodies    = Nothing
  | Map.size s.sectionPaths /= Map.size s0.sectionPaths  = Nothing
  | any (mentionsFrom s0.supply . snd) bound             = Nothing
  | otherwise = Just (MkStateKey s.deferredChoices bound)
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
-- Locals take absolute priority over section\/top-level\/imported bindings of
-- the same name during resolution. Use 'extendKnownGlobalMany' instead for
-- section- and module-level bindings (which must obey section proximity rather
-- than shadow unconditionally).
extendKnownMany :: [CheckInfo] -> Check a -> Check a
extendKnownMany cis = do
  local (markLocalBindings cis . extendEnv cis)

-- | Like 'extendKnownMany', but does NOT mark the bindings as locals. Used for
-- section- and top-level module bindings, whose relative precedence is governed
-- by section proximity ('selectByProximity'), not by unconditional lexical
-- shadowing.
extendKnownGlobalMany :: [CheckInfo] -> Check a -> Check a
extendKnownGlobalMany cis = do
  local (extendEnv cis)

-- | 'extendKnownMany' for the names that a regulative action's pattern binds,
-- which the rest of the rule reads. A name that the pattern kept as the
-- placeholder of an argument it refused as a function ('makeKeptPlaceholder')
-- is also recorded in 'keptPlaceholders': see there for what that changes.
extendKnownBound :: [CheckInfo] -> Check a -> Check a
extendKnownBound cis act =
  extendKnownMany cis (local markKept act)
  where
    kept = [ getUnique r | ci <- cis, ci.isKeptPlaceholder, r <- ci.names ]
    markKept env = env { keptPlaceholders = foldl' (flip Set.insert) env.keptPlaceholders kept }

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
    , errorContext = e.errorContext
    , functionTypeSigs = e.functionTypeSigs
    , declTypeSigs = e.declTypeSigs
    , declareDeclarations = e.declareDeclarations
    , assumeDeclarations = e.assumeDeclarations
    , mixfixRegistry = e.mixfixRegistry
    , computedFields = e.computedFields
    , sectionBinderNames = e.sectionBinderNames
    , sectionBinderDecls = e.sectionBinderDecls
    , fileDefinitions = e.fileDefinitions
    , visibleInputDefaults = e.visibleInputDefaults
    , importedOperatorInputs = e.importedOperatorInputs
    , importedImplicitReaders = e.importedImplicitReaders
    , importedUntypedAssumeReaders = e.importedUntypedAssumeReaders
    , inNonexhaustiveDecide = e.inNonexhaustiveDecide
    , enclosingObligation = e.enclosingObligation
    , heldBackBinders = e.heldBackBinders
    , toALastDay = e.toALastDay
    , onJoinLine = e.onJoinLine
    , datedTraceList = e.datedTraceList
    , inGuard = e.inGuard
    , inOwnSlots = e.inOwnSlots
    , sectionStack = e.sectionStack
    , listCaps = e.listCaps
    , localBindings = e.localBindings
    , inputAt = e.inputAt
    , keptPlaceholders = e.keptPlaceholders
    , knownHeads = e.knownHeads
    , skipDeferred = e.skipDeferred
    , actionPatternPos = e.actionPatternPos
    , unlessOperand = e.unlessOperand
    , scopeDepth = e.scopeDepth
    , bindingDepths =
        if e.scopeDepth > 0 then Map.insert u e.scopeDepth e.bindingDepths else e.bindingDepths
    , openedPhraseItems = e.openedPhraseItems
    , openedReads = e.openedReads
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
    , isKeptPlaceholder = False
    }

-- | The placeholder that an action's pattern keeps, for the rest of the rule,
-- for an argument it refused as a function ('extendKnownBound').
makeKeptPlaceholder :: Resolved -> CheckEntity -> CheckInfo
makeKeptPlaceholder r ce =
  (makeKnown r ce) { isKeptPlaceholder = True }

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
