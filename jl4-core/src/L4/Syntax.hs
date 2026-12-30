{-# LANGUAGE CPP #-}
{-# LANGUAGE TypeFamilies #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE UndecidableInstances #-}
{-# LANGUAGE PatternSynonyms #-}
{-# OPTIONS_GHC -Wno-orphans #-}
module L4.Syntax where

import Base
import L4.Annotation
import L4.Lexer (PosToken (..), FixityDirection, LangTag (..), TokenType (TKeywords), TKeywords (TKExact, TKOf), langMatchRank)
import L4.Parser.SrcSpan (SrcRange)

#if defined(SERIALISE_ENABLED)
import L4.Instances.Serialise ()
import L4.Parser.SrcSpan (SrcPos)
import Codec.Serialise (Serialise (..))
#endif
import Data.Default
import qualified GHC.Generics as GHC
import qualified Generics.SOP as SOP
import Optics
import Optics.Internal.Generic (GPlateInner (..))
import qualified Base.Text as Text
import qualified Data.List.NonEmpty as NE
import Control.Applicative

data Name = MkName Anno RawName
  deriving stock (GHC.Generic, Eq, Ord, Show)
  deriving anyclass (SOP.Generic, NFData)

data RawName =
    NormalName Text
  | QualifiedName (NonEmpty Text) Text
  -- ^ contains the actual name and a list of qualifiers, e.g.
  -- foo.bar becomes @'QualifiedName' bar [foo]@
  | PreDef Text
  -- ^ a name the compiler made up, which no source can write: the parser
  -- never produces it ('L4.Parser.generatedName', 'isGeneratedName')
  deriving stock (GHC.Generic, Eq, Ord, Show)
  deriving anyclass (SOP.Generic, NFData)

data Unique = MkUnique {sort :: !Char, unique :: !Int, moduleUri :: !NormalizedUri}
  deriving stock (GHC.Generic, Eq, Ord, Show)
  deriving anyclass (SOP.Generic, NFData)


data Resolved =
    Def Unique Name        -- ^ defining occurrence of name
  | Ref Name Unique Name   -- ^ referring occurrence of name, original occurrence of name
  | OutOfScope Unique Name -- ^ used to make progress for names where name resolution failed
  deriving stock (GHC.Generic, Eq, Ord, Show)
  deriving anyclass (SOP.Generic, NFData)

-- | Extract the original name, i.e., for referring occurrences, the defining occurrence of the name.
getOriginal :: Resolved -> Name
getOriginal (Def _ n)        = n
getOriginal (Ref _ _ o)      = o
getOriginal (OutOfScope _ n) = n

-- | Extract the unique of a name, should be used for determining name equality.
getUnique :: Resolved -> Unique
getUnique (Def u _)        = u
getUnique (Ref _ u _)      = u
getUnique (OutOfScope u _) = u

traverseResolved :: Applicative f => (Name -> f Name) -> Resolved -> f Resolved
traverseResolved f =  \ case
  Def u n ->  Def u <$> f n
  Ref r u o -> Ref <$> f r <*> pure u <*> pure o
  OutOfScope u n -> OutOfScope u <$> f n

-- | The order-list entry 'L4.TypeCheck.supplyAppNamed' writes for a named
-- argument that supplies a section binder instead of one of the callee's
-- declared parameters. See 'AppNamed'.
implicitSupplyIndex :: Int
implicitSupplyIndex = -1

-- | Extract the raw name from a name.
rawName :: Name -> RawName
rawName (MkName _ raw) = raw

-- | Return the unique and the original name for a resolved name.
getUniqueName :: Resolved -> (Unique, Name)
getUniqueName r = (getUnique r, getOriginal r)

-- | Extract the actual name, i.e., for referring occurrences, the actual referring occurrence.
getActual :: Resolved -> Name
getActual (Def _ n)        = n
getActual (Ref n _ _)      = n
getActual (OutOfScope _ n) = n

-- | Get the actual textual form of a raw name.
rawNameToText :: RawName -> Text
rawNameToText (NormalName n)       = n
rawNameToText (PreDef n)           = n
rawNameToText (QualifiedName qs n) = Text.intercalate "." (NE.toList qs <> [n])

nameToText :: Name -> Text
nameToText = rawNameToText . rawName

-- | Is this pattern /distinguishable/, i.e. clearly a pattern rather than a
-- plain parameter name? True for literals, applied constructors (@JUST x@),
-- cons (@x FOLLOWED BY xs@) and EXACTLY expressions. False for a bare
-- @PatApp n []@, which at parse time (before scope-checking) is ambiguous
-- between a variable binder and a nullary constructor such as @EMPTY@ / @TRUE@.
-- Grouping into a pattern match is only triggered when a clause carries at
-- least one distinguishable pattern ('L4.Parser.decidePatternMatch').
isDistinguishablePat :: Pattern Name -> Bool
isDistinguishablePat = \ case
  PatLit {}     -> True
  PatCons {}    -> True
  PatExpr {}    -> True
  PatApp _ _ ps -> not (null ps)
  PatVar {}     -> False

-- | Does this pattern of a multi-clause group always match its scrutinee
-- /without introducing a new binding/? True for the anonymous wildcard @_@ and
-- for a variable pattern that reuses the scrutinee's own name (so the binding
-- is already in scope). Named wildcards (@_foo@) and differently-named
-- variables still bind, via a WHEN ('L4.Parser.matchClauses').
patAlwaysMatchesAs :: Name -> Pattern Name -> Bool
patAlwaysMatchesAs s (PatApp _ n []) =
  nameToText n == "_" || rawName n == rawName s
patAlwaysMatchesAs _ _ = False

-- | Is this a name the compiler made up ('PreDef')? Such a name has no
-- source of its own, so nothing that offers names to a drafter (completion,
-- the outline) or prints source should show it.
isGeneratedName :: RawName -> Bool
isGeneratedName = \ case
  PreDef _ -> True
  _        -> False

-- | As 'rawNameToText', but dropping any section qualification.
--
-- A constructor or stored record selector declared inside a @§@ gets a
-- section-qualified /spelling/ as well as its bare one (see
-- @specs\/todo\/SECTION-RANKING-SPEC.md@). 'rawNameToText' renders that by
-- joining the section path with @.@, which is right inside L4 and wrong in
-- every export format that gives @.@ its own meaning: in FEEL @.@ is path
-- traversal into a value, and in a diagram label a section heading is noise
-- that crowds out the act. Exporters should therefore ask for the base name
-- and let their own fidelity report account for any collision that creates.
unqualifiedRawNameToText :: RawName -> Text
unqualifiedRawNameToText (QualifiedName _ n) = n
unqualifiedRawNameToText rn                  = rawNameToText rn

-- | As 'nameToText', dropping any section qualification.
unqualifiedNameToText :: Name -> Text
unqualifiedNameToText = unqualifiedRawNameToText . rawName

data Type' n =
    Type   Anno -- ^ the type of types
  | TyApp  Anno n [Type' n] -- ^ an application of a type constructor
  | Fun    Anno [OptionallyNamedType n] (Type' n) -- ^ a function type, with possibly named arguments
  | Forall Anno [n] (Type' n) -- ^ universally quantified type
  | InfVar Anno RawName Int -- ^ only used during type inference
  -- | ParenType Anno (Type' n) -- temporary
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

-- | A kind of a type is its arity.
--
-- (Currently not used in the surface syntax.)
--
type Kind = Int

data TypedName n =
  MkTypedName Anno n (Type' n) (Maybe (Expr n)) (Maybe (Expr n))
  -- ^ 4th field: TYPICALLY default value (Nothing = no default);
  --   5th field: Nothing = stored field, Just expr = computed field (MEANS clause)
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

data OptionallyTypedName n =
  MkOptionallyTypedName Anno n (Maybe (Type' n)) (Maybe (Expr n))
  -- ^ 4th field: TYPICALLY default value (Nothing = no default)
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

data OptionallyNamedType n =
  MkOptionallyNamedType Anno (Maybe n) (Type' n)
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

data TypeSig n =
  MkTypeSig Anno (GivenSig n) (Maybe (GivethSig n))
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

data GivenSig n =
  MkGivenSig Anno [OptionallyTypedName n]
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

data GivethSig n =
  MkGivethSig Anno (Type' n)
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

data Decide n =
  MkDecide Anno (TypeSig n) (AppForm n) (Expr n)
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

data AppForm n =
  MkAppForm Anno n [n] (Maybe (Aka n))
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

data Aka n =
  MkAka Anno [n]
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

data Declare n =
  MkDeclare Anno (TypeSig n) (AppForm n) (TypeDecl n)
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

data Assume n =
  MkAssume Anno (TypeSig n) (AppForm n) (Maybe (Type' n)) (Maybe (Expr n))
  -- ^ 5th field: TYPICALLY default value (Nothing = no default)
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

data Directive n =
    LazyEval Anno (Expr n)
  | LazyEvalTrace Anno (Expr n)
  | Check Anno (Expr n)
  | Contract Anno (Expr n) (Expr n) [Expr n]
  | Assert Anno (Expr n)
  | AssertRefused Anno (Expr n) (Maybe (Expr n))
    -- ^ @#ASSERT REFUSED e [BECAUSE "message"]@ — @e@ must refuse, and when the
    -- optional @BECAUSE@ clause is present the refusal's reason must equal it.
    -- A separate constructor rather than a flag on 'Assert', so that every total
    -- match over 'Directive' is a compile error until it decides what a refusal
    -- assertion means on its surface.
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

-- | How a directive is named to a user: in the editor's code lenses, which
-- pass the name back when they ask for the directive's result, and in its
-- outline. A @#CHECK@ with a contract is named as a plain @#CHECK@ is.
directiveLabel :: Directive n -> Text
directiveLabel = \case
  LazyEval{}      -> "#EVAL"
  LazyEvalTrace{} -> "#EVALTRACE"
  Check{}         -> "#CHECK"
  Contract{}      -> "#CHECK"
  Assert{}        -> "#ASSERT"
  AssertRefused{} -> "#ASSERT REFUSED"

data Event n
  = MkEvent
  { anno :: Anno
  , party :: Expr n
  , action :: Expr n
  , timestamp :: Expr n
  , atFirst :: Bool
  }
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

data Import n =
  MkImport Anno n (Maybe NormalizedUri)
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

data TypeDecl n =
    RecordDecl Anno (Maybe n) [TypedName n]
  | EnumDecl Anno [ConDecl n]
  | SynonymDecl Anno (Type' n)
  | OpaqueDecl Anno
    -- ^ A bodiless @DECLARE T@ (or @DECLARE T x@): an opaque nominal type,
    -- like Haskell's @data T@ with no constructors. It has no constructors and
    -- no fields, so a value of it arises only as a parameter (a @GIVEN@, a
    -- section @GIVEN@, an @ASSUME@ term, or a JSON input at a service
    -- boundary). This is the ruled spelling for the type role of
    -- @ASSUME T IS A TYPE@ (@specs/todo/IMPLICIT-PROPS-DESIGN.md@ §11.1);
    -- the type checker gives both the same entity, a 'KnownType' with no
    -- expansion and no constructors. Its 'Anno' is empty: the parser's
    -- alternative consumes no token.
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

data ConDecl n =
  MkConDecl Anno n [TypedName n]
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

data Expr n =
    And        Anno (Expr n) (Expr n)
    -- (var1 AND var3) AND {- Comment -}var2
    -- [AnnoHole, CSN "AND", CSN " ", CSN "{- Comment -}", AnnoHole]
  | Or         Anno (Expr n) (Expr n)
  -- regulative and / or
  | RAnd        Anno (Expr n) (Expr n)
  | ROr         Anno (Expr n) (Expr n)
  | Implies    Anno (Expr n) (Expr n)
  | Equals     Anno (Expr n) (Expr n)
  | Not        Anno (Expr n)
  | Plus       Anno (Expr n) (Expr n)
  | Minus      Anno (Expr n) (Expr n)
  | Times      Anno (Expr n) (Expr n)
  | DividedBy  Anno (Expr n) (Expr n)
  | Modulo     Anno (Expr n) (Expr n)
  | Cons       Anno (Expr n) (Expr n)
  | Leq        Anno (Expr n) (Expr n)
  | Geq        Anno (Expr n) (Expr n)
  | Lt         Anno (Expr n) (Expr n)
  | Gt         Anno (Expr n) (Expr n)
  | Proj       Anno (Expr n) n -- record projection, we could consider making this yet another function application syntax
  | Lam        Anno (GivenSig n) (Expr n)
  | App        Anno n [Expr n]
  | AppNamed   Anno n [NamedExpr n] (Maybe [Int])
    -- ^ Named application. The @Maybe [Int]@ is the order of the arguments,
    -- filled in by the type checker: entry @k@ says which of the callee's
    -- parameters argument @k@ supplies.
    --
    -- Declared parameters are numbered from zero. A NEGATIVE entry
    -- ('implicitSupplyIndex') marks an argument that supplies a /section
    -- binder/ rather than a declared parameter — a name the callee does not
    -- take but transitively reads (R1). 'L4.Discharge.dischargeModule' turns
    -- every such site into a plain 'App' by putting the supplied value in the
    -- binder's discharged parameter position, so a negative entry surviving
    -- into evaluation means the module was not discharged, which
    -- 'L4.EvaluateLazy.Machine' reports rather than sorting into place.
  | Update     Anno (Expr n) [NamedExpr n] (Maybe UpdateTarget)
    -- ^ Record update: @\<base\> BUT WITH f IS v, …@ (RECORD-UPDATE-SPEC R2/R3).
    -- The head is an 'Expr' rather than a 'Name' because the surface admits a
    -- parenthesised expression as well as a bare name (R5); the field list is
    -- a non-empty PARTIAL subset of the base type's stored fields, and every
    -- field not written carries through from the base (R4).
    --
    -- This node is decided in the PARSER by the @BUT@ token — no name
    -- resolution and no type information are consulted — and it survives type
    -- checking into 'L4.TypeCheck.Types.CheckResult.program', so the printers
    -- and the LSP see what the author wrote (R3.1). What evaluates or
    -- translates it first turns it into a TOTAL 'AppNamed' whose carried
    -- fields are projections of the base ("L4.Elaborate"): the evaluator when
    -- it reaches the node, a translator over the whole module beforehand.
    --
    -- The 'UpdateTarget' is 'Nothing' as parsed, and the type checker fills it
    -- in, as it fills in 'AppNamed''s order list.
  | Phrase     Anno [Expr n]
    -- ^ Two or more items written one after another, as parsed: names,
    -- literals, brackets and fields, and last perhaps a block such as @IF@.
    -- Which names are words of mixfix rules, and so which calls the phrase
    -- makes, depends on scope, so the type checker decides it
    -- ('L4.TypeCheck.Phrase'). No checked expression is a 'Phrase'.
  | IfThenElse Anno (Expr n) (Expr n) (Expr n)
  | MultiWayIf Anno [GuardedExpr n] (Expr n)
  | Regulative Anno (Deonton n)
  | Ended      Anno [Ending n] (Expr n) (Maybe (Expr n))
    -- ^ a part of a contract and the lines that end it (UNTIL-SPEC): the ending
    -- lines, in the order written, the part, and what follows whichever ending
    -- comes. That last is written only beside a single line with no @HENCE@ of
    -- its own.
  | Consider   Anno (Expr n) [Branch n]
  -- | ParenExpr  Anno (Expr n) -- temporary
  | Lit        Anno Lit
  | Percent    Anno (Expr n)
  | List       Anno [Expr n] -- list literal
  | Where      Anno (Expr n) [LocalDecl n]
  | LetIn      Anno [LocalDecl n] (Expr n) -- LET bindings IN body (bindings-first, unlike Where)
  | Event      Anno (Event n)
  | Fetch      Anno (Expr n)
  | Env        Anno (Expr n)  -- environment variable name
  | Post       Anno (Expr n) (Expr n) (Expr n)  -- url, headers, body
  | Record     Anno (Maybe (Expr n)) (Expr n) (Expr n) Bool (Maybe (Expr n))
    -- ^ append to the ledger (STATE-AS-LEDGER M1). An optional /recipient/
    -- party-qualifier, a cell expr, a value expr, an isOfficial flag, and an
    -- optional @HENCE@ continuation (M5).
    --
    -- The leading 'Maybe (Expr n)' is the /recipient/ qualifier of an @ADVISE@
    -- write (the feature was first called NOTIFY v1): the symmetric WRITE to
    -- 'ReadCell'\'s cross-party READ. @Nothing@ is the M1 own
    -- write (@RECORD <cell> IS <v>@ lands in the acting party's OWN ledger);
    -- @Just q@ is the recipient-qualified write (@RECORD q's <cell> IS <v>@), in
    -- which the acting party performs the write but the value lands in @q@'s own
    -- ledger, keyed via the SAME 'keyParty' that @RECALL q's <cell>@ reads
    -- from — so an ADVISE write and a recipient's read match by construction.
    -- Parser-enforced invariant: @isOfficial == True@ (@COMMIT@/@ATTEST@) implies
    -- the recipient 'Maybe' is 'Nothing' (an official write has no recipient),
    -- mirroring 'ReadCell'\'s @isOfficial ⟹ no party@ invariant.
    --
    -- The isOfficial flag: 'False' = @RECORD@ (the acting party's own ledger,
    -- or a recipient's own ledger when qualified), 'True' = @COMMIT@/@ATTEST@
    -- (the shared official record). The flag is stored faithfully so M4 can split
    -- own/official.
    --
    -- The final 'Maybe (Expr n)' is the M5 @HENCE@ continuation: 'Nothing' is the
    -- M1 expression-position form (@RECORD <cell> IS <v>@ evaluates to @v@);
    -- @Just k@ makes the write an *event-free deontic step* (@RECORD <cell> IS <v>
    -- HENCE k@), so the write fires its effect and then forwards @[time, events]@
    -- straight to @k@ — the @do { tell (x ↦ v); k }@ correspondence (spec App. B).
  | ReadNorm   Anno ReadWord n (Maybe (Expr n)) DeonticModal n Int ReadBranch (Maybe (Expr n))
    -- ^ read the norm log: what has become of a norm (NORM-LOG-SPEC N4b,
    -- the spelling of the read; built by Claude 2026-11-24, pending Meng's
    -- review, the fallback of the card's option A).
    -- @OUTSTANDING (PARTY p MUST act _ [UNDER LEST]) [AS OF e]@, and the
    -- three other phrases of 'ReadWord'. A BOOLEAN: true when any norm the
    -- pattern matches is in the state the phrase names, as at the instant.
    --
    -- The fields, in source and hole order: the phrase, a marker name (below),
    -- the bearer (@PARTY _@ is 'Nothing'), the modal, the action's constructor, how many @_@ stand
    -- for its arguments, the branch, and the @AS OF@ instant (the event's own
    -- instant, as @THE TIME OF THE ACTION@ has it, when 'Nothing'). The phrase, the modal,
    -- the count and the branch carry no tokens of their own: the words are
    -- tokens of this node's 'Anno' and these fields are placeholder holes, as
    -- 'ReadCell'\'s 'RecallMode' is.
    --
    -- The marker name carries no tokens either. It is the phrase's spelling,
    -- and the checker resolves it to 'normLogReadUnique', so that a module's
    -- reads are found from its names alone ('moduleReadsNormLog'), the way a
    -- use of JSONDECODE is: a walk over every expression of a module to find
    -- them cost several times the evaluation it was asked before.
  | ReadCell   Anno (Maybe (Expr n)) Bool RecallMode (Expr n)
    -- ^ read a cell back from the ledger (STATE-AS-LEDGER M1.5 / M4.5).
    -- @RECALL [ALL] [<party>'s | OFFICIAL's] <cell>@. (@OFFICIAL@ is a
    -- case-sensitive keyword, all-caps like @RECORD@/@COMMIT@/@RECALL@; lowercase
    -- @official@ remains an ordinary identifier.)
    --
    -- The fields are: an optional /party-qualifier/ expression, an /isOfficial/
    -- flag, a 'RecallMode' (last-write-wins vs collect-all, approach B), and the
    -- /cell/ expr (a string-keyed path: a backtick ident or string literal, the
    -- same surface as 'Record').
    --
    -- The 'RecallMode' axis is orthogonal to the party/official axis: any of the
    -- six combinations (own/party/official x last/all) is well-formed. With
    -- 'RecallLast' the read is last-write-wins and yields @MAYBE a@; with
    -- 'RecallAll' (@RECALL ALL …@) it folds EVERY 'Assign' to the cell into a
    -- @LIST OF a@, oldest->newest (empty list when never written — deliberately
    -- NOT @NOTHING@, the intended difference from plain @RECALL@'s @MAYBE a@).
    --
    --   * @RECALL <cell>@            — @(Nothing, False)@: read the CURRENT acting
    --     party's own ledger (the M1.5 default, unchanged).
    --   * @RECALL <party>'s <cell>@  — @(Just party, False)@: read ANOTHER party's
    --     OWN ledger. The party qualifier is a NAME-RESOLVED expression (the same
    --     party value a PARTY clause uses), keyed via @keyParty@ so the
    --     read key matches a write key exactly.
    --   * @RECALL OFFICIAL's <cell>@ — @(Nothing, True)@: read the shared OFFICIAL
    --     record (the COMMIT/ATTEST target).
    --
    -- Parser-enforced invariant: @isOfficial == True@ implies the @Maybe@ is
    -- 'Nothing' (an official read has no party qualifier). This mirrors 'Record'\'s
    -- flat (cell, val, isOfficial, mHence) encoding rather than a parameterized
    -- sum, so no extra instance derivation is needed.
    --
    -- It forward-evaluates the cell to a 'Path', reads the latest 'snapshot'
    -- projection of the routed M0/M4 ledger, and yields @MAYBE a@ — @JUST v@ if
    -- the cell has been written there, @NOTHING@ otherwise.
  | Concat     Anno [Expr n] -- string concatenation
  | AsString   Anno (Expr n) -- type coercion to string
  | Breach     Anno (Maybe (Expr n)) (Maybe (Expr n))
    -- ^ @BREACH [BY party] [BECAUSE reason]@. The @BY@ expression is a party
    -- or a @LIST@ of parties (R-T3, EVERY-EACH-QUANTIFIER-SPEC §6.1, built
    -- 2026-09-15): the checker accepts either at the contract's party type
    -- and leaves no mark, so the machine tells them apart by the value's
    -- shape — one declared failure per element, duplicates kept. A list
    -- literal with nobody in it is a check-time error; a computed list that
    -- turns out empty is a run-time error. Neither is a breach naming nobody.
  | Refuse     Anno (Expr n)
    -- ^ @REFUSE "message"@ — the model declines to answer. Evaluating a
    -- 'Refuse' raises a refusal: a determinate outcome that is neither a value,
    -- nor an evaluation error, nor an unknown fact the boundary can supply, and
    -- that no rule in the language can observe or convert into an answer.
    --
    -- The message is parsed as a literal (see 'L4.Parser.refuse') and checked
    -- against STRING, so a refusal's reason is statically known. That keeps the
    -- payload out of the machine's frame stack ('L4.EvaluateLazy.Machine.unwindFrame'
    -- is deliberately wildcard-free) and keeps a per-reason static analysis
    -- possible.
  | Inert      Anno Text InertContext  -- ... "inert text" - grammatical scaffolding with context-aware evaluation
  | Lifecycle  Anno LifecyclePoint
    -- ^ @THE JOIN@, @THE DEADLINE@ or @THE ARMING@ as a VALUE: a NUMBER, the
    -- instant that position had in the life of the nearest enclosing
    -- obligation (EVERY-EACH-QUANTIFIER-SPEC §2.6 card B1, RULED 2026-09-21;
    -- built 2026-10-24, in part — the 'Anchor' slot keeps its own three
    -- constructors, see there). Scope is lexical: the noun reads the
    -- bindings of the environment it is evaluated in, which a hand-off made
    -- ('L4.EvaluateLazy.Machine.bindLifecycle'), so a @WHERE@ alias over a
    -- noun captures that hand-off's instant and carries it inward, while a
    -- noun written inside an obligation VALUE reads the hand-off it is
    -- attached to. The checker applies the anchor's position refusals to it
    -- ('L4.TypeCheck.checkLifecycle'). The point carries no tokens: @THE@ and
    -- the noun are tokens of this node's own 'Anno', and the point's field
    -- is a placeholder hole, the way 'ReadCell'\'s 'RecallMode' is.
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

-- | The questions a read of the norm log asks (NORM-LOG-SPEC N4b, the
-- phrases of @specs/todo/norm-log-howto-draft.md@; the keyword table of the
-- read lives here, in 'readWordText', and nowhere else). One word for each
-- state the log keeps (STATES card, 2026-12-26: build B first, then C, then B
-- again on C's primitives): a @MUST@ is performed or fails (and a failure is
-- repaired or not), a @MAY@ is exercised or lapses, a @SHANT@ is violated or
-- kept; @OUTSTANDING@ is for all three.
data ReadWord
  = ReadOutstanding         -- ^ @OUTSTANDING@: armed, with no fate yet (N13)
  | ReadPerformed           -- ^ @PERFORMED@: a @MUST@ that was done
  | ReadEverFailed          -- ^ @EVER FAILED@: the spec's FAILED, cured or not
  | ReadUncured             -- ^ @UNCURED@: failed, and the reparation its @LEST@ armed not fulfilled (CURED card, 2026-12-26; N8)
  | ReadRepaired            -- ^ @REPAIRED@: failed, and the reparation its @LEST@ armed fulfilled (CURED card; N8)
  | ReadExercised           -- ^ @EXERCISED@: a @MAY@ that was used
  | ReadLapsed              -- ^ @LAPSED@: a @MAY@ nobody used before its deadline
  | ReadViolated            -- ^ @VIOLATED@: a @SHANT@ that was done
  | ReadKept                -- ^ @KEPT@: a @SHANT@ whose window ended with it not done
  deriving stock (GHC.Generic, Eq, Ord, Show, Enum, Bounded)
  deriving anyclass (SOP.Generic, NFData)

-- | Which branch a read pattern narrows to: a bare pattern matches every
-- branch (card condition 3), @UNDER LEST@ and @UNDER HENCE@ narrow it.
data ReadBranch
  = ReadAnyBranch
  | ReadUnderLest
  | ReadUnderHence
  deriving stock (GHC.Generic, Eq, Ord, Show, Enum, Bounded)
  deriving anyclass (SOP.Generic, NFData)

-- | The words of each phrase, in ONE place: the printer, the diagnostics and
-- the highlighter's list read this.
readWordText :: ReadWord -> Text
readWordText = \ case
  ReadOutstanding -> "OUTSTANDING"
  ReadPerformed   -> "PERFORMED"
  ReadEverFailed  -> "EVER FAILED"
  ReadUncured     -> "UNCURED"
  ReadRepaired    -> "REPAIRED"
  ReadExercised   -> "EXERCISED"
  ReadLapsed      -> "LAPSED"
  ReadViolated    -> "VIOLATED"
  ReadKept        -> "KEPT"

-- | The words that fit a rule of this modal (STATES card, condition 2, 2026-12-26):
-- a @MUST@ (or a @DO@, which fails on the same terms) is performed or fails, a
-- @MAY@ is exercised or lapses, a @SHANT@ is violated or kept, and any of them is
-- outstanding until one of those happens.
readWordsFor :: DeonticModal -> [ReadWord]
readWordsFor = \ case
  DMust    -> [ReadOutstanding, ReadPerformed, ReadEverFailed, ReadUncured, ReadRepaired]
  DDo      -> readWordsFor DMust
  DMay     -> [ReadOutstanding, ReadExercised, ReadLapsed]
  DMustNot -> [ReadOutstanding, ReadViolated, ReadKept]

-- | Is the word one a rule of this modal can be asked?
readWordFits :: ReadWord -> DeonticModal -> Bool
readWordFits w m = w `elem` readWordsFor m

-- | @UNDER LEST@, @UNDER HENCE@, or nothing.
readBranchText :: ReadBranch -> Text
readBranchText = \ case
  ReadAnyBranch  -> ""
  ReadUnderLest  -> "UNDER LEST"
  ReadUnderHence -> "UNDER HENCE"

-- | Which lifecycle position a 'Lifecycle' expression names. The same three
-- an 'Anchor' names after @OF@; 'lifecyclePointOfAnchor' maps one onto the
-- other.
data LifecyclePoint
  = LifecycleJoin      -- ^ @THE JOIN@
  | LifecycleDeadline  -- ^ @THE DEADLINE@
  | LifecycleArming    -- ^ @THE ARMING@
  | LifecycleInstant
    -- ^ @THE TIME OF THE ACTION@: the contract clock at the point the
    -- expression runs (NORM-LOG-SPEC N4, P2). Not an anchor: no @OF THE TIME
    -- OF THE ACTION@, and 'lifecyclePointOfAnchor' never returns it. Available
    -- inside a @PROVIDED@ guard, where it is the stamp of the event being
    -- matched. Spelled @THE INSTANT@ until the rename ruled on 2026-12-26
    -- (card STAMP); the old spelling still parses, to this constructor, and
    -- the checker warns of it ('L4.TypeCheck.Types.RenamedLifecycleNoun')
  deriving stock (GHC.Generic, Eq, Ord, Show, Enum, Bounded)
  deriving anyclass (SOP.Generic, NFData)

-- | The lifecycle position an anchor names, if it names one: a bare noun
-- (@OF THE JOIN@), or a lifecycle value that is the WHOLE anchor
-- (@OF (THE JOIN)@, §2.6 B1). The two spellings are two trees with one
-- meaning, and every consumer that asks "which noun is this anchor?" asks
-- here, so they cannot drift apart: until 2026-10-24 the check-time
-- empty-window refusal matched the bare constructors only and let
-- @AFTER 30 WITHIN 5 OF (THE JOIN)@ through
-- (@not-ok/tc/after-empty-window-value.l4@). An anchor that does
-- arithmetic on a noun (@OF (THE JOIN PLUS 5)@) names an instant, not the
-- position, and is 'Nothing'.
lifecyclePointOfAnchor :: Anchor n -> Maybe LifecyclePoint
lifecyclePointOfAnchor = \ case
  AnchorJoin _     -> Just LifecycleJoin
  AnchorDeadline _ -> Just LifecycleDeadline
  AnchorArming _   -> Just LifecycleArming
  AnchorAt _ (Lifecycle _ p) -> Just p
  AnchorAt _ _     -> Nothing

-- | The words a drafter writes for a lifecycle position, in ONE place: the
-- printer, the diagnostics and the run-time refusals read this.
lifecyclePointWords :: LifecyclePoint -> Text
lifecyclePointWords = \ case
  LifecycleJoin     -> "THE JOIN"
  LifecycleDeadline -> "THE DEADLINE"
  LifecycleArming   -> "THE ARMING"
  LifecycleInstant  -> "THE TIME OF THE ACTION"

-- | The noun alone, as the identifier it is spelled like (@JOIN@,
-- @DEADLINE@, @ARMING@): the nouns are not reserved words, so a program may
-- bind one of these names. The time of the action is five words and no
-- identifier, so only a backquoted name spelled out in full is hidden by it.
lifecyclePointNoun :: LifecyclePoint -> Text
lifecyclePointNoun = \ case
  LifecycleJoin     -> "JOIN"
  LifecycleDeadline -> "DEADLINE"
  LifecycleArming   -> "ARMING"
  LifecycleInstant  -> "TIME OF THE ACTION"

-- | Context for inert element evaluation.
-- Inert elements evaluate to the identity for their containing boolean operator.
data InertContext
  = InertCtxAnd   -- ^ In AND context, evaluates to True (AND identity)
  | InertCtxOr    -- ^ In OR context, evaluates to False (OR identity)
  | InertCtxNone  -- ^ Default context, evaluates to True
  deriving stock (GHC.Generic, Eq, Ord, Show)
  deriving anyclass (SOP.Generic, NFData)

-- | How a @RECALL@ projects the append-only ledger (STATE-AS-LEDGER approach B).
-- A named sum (rather than a second bare 'Bool' adjacent to @isOfficial@ in
-- 'ReadCell') so the last-vs-all axis is distinct from the own/party/official
-- axis and cannot be silently transposed at a deconstruction site.
data RecallMode
  = RecallLast  -- ^ @RECALL …@: last-write-wins, yields @MAYBE a@.
  | RecallAll   -- ^ @RECALL ALL …@: collect every assignment, yields @LIST OF a@.
  deriving stock (GHC.Generic, Eq, Ord, Show)
  deriving anyclass (SOP.Generic, NFData)

-- | Which record a checked 'Update' rebuilds: its constructor, and the
-- constructor's fields in the order they are declared, which are all that
-- "L4.Elaborate" needs to know beyond the update itself.
--
-- Held as uniques and spellings rather than as 'Resolved', so that a traversal
-- over the names of a module does not find references the author never wrote.
data UpdateTarget = MkUpdateTarget
  { constructor :: (Unique, RawName)
  , fields      :: [(Unique, RawName)]
  }
  deriving stock (GHC.Generic, Eq, Ord, Show)
  deriving anyclass (SOP.Generic, NFData)

pattern Var :: Anno -> n -> Expr n
pattern Var ann n = App ann n []

-- | Whether this is a field list that has to be bracketed when it is written
-- inside the value of another field (RECORD-UPDATE-SPEC R6). The first argument
-- says whether that field belongs to a @BUT WITH@; the second says whether a
-- field list uses commas.
--
-- A @BUT WITH@ list with commas always has to be: a comma after it could be
-- read as its own or as the enclosing list's. A record's @WITH@ list with
-- commas has to be only inside a @BUT WITH@. Inside another record the field it
-- takes is reported as missing from that record, but a @BUT WITH@ lists only
-- what changes, so nothing would report it.
fieldListNeedingBrackets :: Bool -> ([NamedExpr n] -> Bool) -> Expr n -> Bool
fieldListNeedingBrackets inUpdate usesCommas = \ case
  Update _ _ nes _   -> usesCommas nes
  AppNamed _ _ nes _ -> inUpdate && usesCommas nes
  _                  -> False

-- | The first expression picked out by @wanted@ that the text of this
-- expression ends in, with no brackets around it. The first argument says
-- which nodes were written in brackets, because nothing inside one can run on
-- past its closing bracket.
trailingExpr :: (Expr n -> Bool) -> (Expr n -> Bool) -> Expr n -> Maybe (Expr n)
trailingExpr bracketed wanted = go
 where
  go e
    | bracketed e = Nothing
    | wanted e    = Just e
    | otherwise = case e of
        Update _ _ nes _            -> ofLast (namedValues nes)
        AppNamed _ _ nes _          -> ofLast (namedValues nes)
        App _ _ es                  -> ofLast es
        -- A phrase as parsed ends where its last item does.
        Phrase _ es                 -> ofLast es
        List _ es                   -> ofLast es
        Concat _ es                 -> ofLast es
        And _ _ r                   -> go r
        Or _ _ r                    -> go r
        RAnd _ _ r                  -> go r
        ROr _ _ r                   -> go r
        Implies _ _ r               -> go r
        Equals _ _ r                -> go r
        Plus _ _ r                  -> go r
        Minus _ _ r                 -> go r
        Times _ _ r                 -> go r
        DividedBy _ _ r             -> go r
        Modulo _ _ r                -> go r
        Cons _ _ r                  -> go r
        Leq _ _ r                   -> go r
        Geq _ _ r                   -> go r
        Lt _ _ r                    -> go r
        Gt _ _ r                    -> go r
        Not _ r                     -> go r
        Lam _ _ r                   -> go r
        IfThenElse _ _ _ r          -> go r
        MultiWayIf _ _ r            -> go r
        Consider _ _ bs             -> ofLast [ r | MkBranch _ _ r <- bs ]
        LetIn _ _ r                 -> go r
        Where _ r locals            -> ofLast (r : [ body | LocalDecide _ (MkDecide _ _ _ body) <- locals ])
        Fetch _ r                   -> go r
        Env _ r                     -> go r
        Post _ _ _ r                -> go r
        Regulative _ d              -> ofLast (toList d.hence <> toList d.lest)
        Ended _ _ part next         -> go (fromMaybe part next)
        Record _ _ _ v _ h          -> go (fromMaybe v h)
        Breach _ p r                -> ofLast (toList p <> toList r)
        _                           -> Nothing

  ofLast = \ case
    []     -> Nothing
    [x]    -> go x
    _ : xs -> ofLast xs

  namedValues nes = [ v | MkNamedExpr _ _ v <- nes ]

data GuardedExpr n =
  MkGuardedExpr Anno (Expr n) (Expr n)
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

-- | A Deonton (from Greek δέον "duty" + -on) is the atomic unit of normative content.
-- It represents a deontic position: what a party must, may, or must not do.
-- The name parallels physics terminology (electron, photon) to suggest a fundamental particle
-- of deontic logic. Encompasses obligations, permissions, and prohibitions.
--
-- Structure: PARTY ... MUST/MAY/SHANT ... AFTER ... WITHIN/BEFORE ... HENCE ... LEST
--
-- The field order is the source order, and it is load-bearing: the exactprint
-- and semantic-token traversals zip a node's 'AnnoHole's against its fields
-- positionally ('flattenConcreteNodes', 'traverseCsnWithHoles'). The window's
-- opening edge (@AFTER@) precedes its closing edge (@WITHIN@ \/ @BEFORE@), and
-- the @ONCE@ join line sits between the closing edge and the @HENCE@, as in
-- the source.
data Deonton n
  = MkDeonton
  { anno :: Anno
  , subject :: Subject n
    -- ^ who is bound: one @PARTY@, or @EVERY@ member of a cast (see 'Subject')
  , action :: RAction n
  , opens :: Maybe (Opening n)
    -- ^ @AFTER d [OF anchor]@ \/ @AFTER date@ on the act: the instant the
    -- window OPENS (EVERY-EACH-QUANTIFIER-SPEC §5.1.2, R-X5; built
    -- 2026-09-16). An act before it is a nullity, reported (R-X6).
  , due :: Maybe (Deadline n)
    -- ^ @WITHIN d [OF anchor]@ \/ @BEFORE date@ on the act: bounds each
    -- performance — the window's CLOSING edge
  , until :: Maybe (Ending n)
    -- ^ @UNTIL PARTY p DOES a@ as a line of a ban: 'Ended' with the ban as its
    -- part, for a ban that has only this one ending and nothing after it. On any
    -- other rule the parser refuses it, and names the heading
  , join :: Maybe (Join n)
    -- ^ the @ONCE …@ line: when a quantified obligation's continuation fires
    -- (see 'Join'). Mandatory under an 'Every' that has a @HENCE@ or @LEST@;
    -- an error under a 'Party'. Both enforced by the type checker.
  , hence :: Maybe (Expr n)
  , lest :: Maybe (Expr n)
  }
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

-- | The subject of a 'Deonton': who the deontic position binds.
--
-- EVERY-EACH-QUANTIFIER-SPEC §2.4 (RULED 2026-09-07): @Quantifier Pattern [Filter]@,
-- @Pattern ::= Constructor Variable | Variable@, the variable last.
data Subject n
  = Party Anno (Expr n)
    -- ^ @PARTY e@: one party, an expression of the contract's party type.
  | Every Anno (Maybe n) n (Maybe (Expr n)) (Maybe (Filter n))
    -- ^ @EVERY [Cast] v [IN roll] [WHO filter | WHOSE filter]@: one obligation per member of
    -- the cast, narrowed to those built by the constructor @Cast@ when it is
    -- given (@EVERY Tenant t@ — 'Tenant' is a /constructor/ of the party type
    -- under the value-actor encoding, not a type) and to those satisfying
    -- @filter@ when it is given.
    --
    -- The fields, in source and hole order: the cast, the variable, the @IN@
    -- ROLL, the filter ('Filter': @WHO@ or @WHOSE@).
    --
    -- The variable @v@ is bound, at the party type, in the filter, the action,
    -- the act's @WITHIN@, @HENCE@ and @LEST@ — but NOT in the @IN@ roll, and
    -- NOT in the @WITHIN@ after @ONCE@. Both of those are read once for the
    -- WHOLE group, before there is any member to speak of, so neither may
    -- depend on one (see 'L4.TypeCheck.checkDeonton').
    --
    -- The bare form @EVERY v@ ranges over every value of the party type.
    --
    -- Evaluation (phase 2, built 2026-09-08) needs a ROLL — a list to draw the
    -- cast from — because a party type is normally open (spec §2.2.7.5 point
    -- 5). @IN xs@ says it outright (spec §11.0.2, built 2026-09-08); with no
    -- @IN@, the machine falls back to reading it out of an @elem v xs@
    -- conjunct of the filter (spec §11.0). See
    -- 'L4.EvaluateLazy.Machine.startRollCall'. Blame on a failed barrier
    -- with no @LEST@ is spec §6.1's blame list: every member that did not
    -- complete, in roll order, each with its own action and deadline
    -- ('ReasonForBreach' carries a non-empty list of failures; R-T3, built
    -- 2026-09-15). A barrier's own @LEST BREACH@ names whom the drafter
    -- names — a party, or @BY LIST a, b@ — and nobody otherwise.
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

-- | The join line of a quantified obligation (EVERY-EACH-QUANTIFIER-SPEC
-- §2.2.7.4 and §2.4; R-Q1 RULED 2026-09-07, R-T1\/R-T2 RULED 2026-09-06): when
-- the continuation fires.
--
-- > ONCE ALL HAVE [WITHIN d]    -- the barrier: HENCE once, at the last completion
-- > UPON EACH     [WITHIN d]    -- the fork:   HENCE once per completion
--
-- The two are separate constructors rather than two 'Threshold's because they
-- are triggered differently: every @ONCE@ threshold is LEVEL-triggered and
-- fires once when the threshold is met, while the fork is EDGE-triggered and
-- fires per completion. Phase 3's count and measure thresholds
-- (@ONCE SOME 2 OF … HAVE@, @ONCE sum OF amount AT LEAST rent@) and their
-- conjunctions are all level-triggered, so they join 'Threshold'; the fork
-- never could. R-Q1 (Meng, 2026-09-07): /"Let's rule fork words in favour of
-- UPON EACH. We can always change our minds about this in future at relatively
-- low engineering cost."/
--
-- A bare @HENCE@ or @LEST@ directly under an @EVERY@ is a check error naming
-- both spellings ('L4.TypeCheck.checkDeonton'): a barrier default would
-- silently reverse what a single-party @MAY … HENCE@ means today. The
-- @WITHIN@ on either form bounds the /state/ — one deadline on the whole —
-- where the deonton's own @WITHIN@ bounds each act (R-T2).
data Join n
  = JoinOnce Anno (Threshold n) (Maybe (Deadline n))
    -- ^ @ONCE Threshold [WITHIN d]@ — level-triggered.
  | JoinUpon Anno UponEach (Maybe (Deadline n))
    -- ^ @UPON EACH [WITHIN d]@ — edge-triggered. The words live in their own
    -- node so the LSP can highlight @EACH@ (an identifier token, not a
    -- keyword) as the marker word it is, without that override reaching the
    -- deadline expression's own identifiers.
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

-- | The @UPON EACH@ marker. It carries no payload: its 'Anno' holds the two
-- source tokens, which is what lets the derived exactprint and semantic-token
-- instances place them without a hand-written arm.
--
-- @EACH@ is deliberately NOT a keyword (R-Q1): it is matched as the identifier
-- token spelled @EACH@, so a program may still name a value @EACH@.
data UponEach = MkUponEach Anno
  deriving stock (GHC.Generic, Eq, Ord, Show)
  deriving anyclass (SOP.Generic, NFData)

-- | What an @ONCE@ join waits for (spec §2.2.7.3). Phase 1 carries only the
-- barrier; the count and measure forms — @SOME 2 OF … HAVE@,
-- @sum OF amount AT LEAST rent@, @Threshold AND Threshold@ — are phase 3 and
-- become further constructors carrying their expressions, which is why the
-- type is parameterised although the phase-1 constructor does not mention @n@.
--
-- The fork is NOT here: it is 'JoinUpon'. See 'Join'.
--
-- Each constructor's 'Anno' holds its own words, so the derived exactprint and
-- semantic-token instances need no hand-written arm.
data Threshold n
  = AllHave Anno
    -- ^ @ALL HAVE@ — count = cast: the barrier.
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

-- | The window's CLOSING edge: a deadline. Two spellings, told apart by the
-- keyword and, behind it, by the argument's type (EVERY-EACH-QUANTIFIER-SPEC
-- §5.1.2, R-X5, RULED 2026-09-07; built 2026-09-16):
--
--   * @WITHIN d [OF anchor]@ — a DURATION, in either of its two positions:
--     on the act (bounding each performance) or on the join line (bounding
--     the whole, R-T2). @d@ is a NUMBER of clock units; the optional anchor
--     says what it counts from (§5.1, R-Q7; spellings RULED 2026-09-07,
--     R-Q7A\/B\/C, §5.1.1; built 2026-09-15). @WITHIN date@ is a check error
--     naming @BEFORE@.
--   * @BEFORE date@ — an ABSOLUTE instant, a DATE, lowered to the trace's
--     clock by its serial (as @DATE_SERIAL@ computes it). Act position only:
--     on a join line it is refused by the checker (not built there).
--     @BEFORE duration@ is a check error naming @WITHIN@.
--
-- Unanchored, a @WITHIN@ counts from where the language puts it — the join's
-- firing under @HENCE@, and under @LEST@ the failure time (§5.2, built
-- 2026-09-16): the missed deadline for a @MUST@\/@DO@\/@MAY@ and for a
-- barrier's state layer, the violating event's stamp for a @SHANT@ — and,
-- when the act also has an @AFTER@, from the instant the window OPENED
-- (§5.1.2.2, RULED 2026-09-16: bare @AFTER d1 WITHIN d2@ RE-ANCHORS, the
-- window is @[a+d1, a+d1+d2]@; the two-offset window @[a+d1, a+d2]@ is
-- written with an explicit anchor on this edge, @WITHIN d2 OF THE JOIN@).
-- Anchored, it is ABSOLUTE: the deadline is the
-- anchor's instant plus @d@, whatever the clock read when the obligation was
-- entered; a deadline already past at arming is then revealed by the first
-- event, which is correct and not an error.
--
-- The fields, in source and hole order: the duration, then the anchor (for
-- @WITHIN@); the instant (for @BEFORE@). The keyword is a token of this
-- node's own 'Anno', so the exactprint and semantic-token traversals place it
-- without a hand-written arm; the layout printer prints it from the
-- constructor ('L4.Print.closingClause').
data Deadline n
  = MkDeadline Anno (Expr n) (Maybe (Anchor n))
    -- ^ @WITHIN d [OF anchor]@ — the duration @d@ (a NUMBER), then @OF …@
    -- when written (see 'Anchor')
  | MkBefore Anno (Expr n)
    -- ^ @BEFORE date@ — the instant (a DATE)
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

-- | The window's OPENING edge: @AFTER d [OF anchor]@ (a DURATION from the
-- anchor, or from the obligation's own clock when unanchored) or
-- @AFTER date@ (an ABSOLUTE instant, a DATE; an anchor there is a check
-- error). EVERY-EACH-QUANTIFIER-SPEC §5.1.2, R-X5; the early act RULED
-- 2026-09-07 (R-X6): an act before the window opens is a NULLITY — not
-- performance, not a breach — the obligation stays live with its deadline
-- untouched, and the run REPORTS the early act ('L4.EvaluateLazy.Machine',
-- @Contract10@; the note reaches the directive's result). Bare
-- @AFTER d1 WITHIN d2@ re-anchors: the @WITHIN@ counts from the instant the
-- window opened (§5.1.2.2, RULED 2026-09-16). An @AFTER@ with no closing
-- edge is a window that opens and never closes — a right that vests and does
-- not expire. Act position only: no join line carries one.
--
-- Mirrors 'Deadline': the fields, in source and hole order, are the offset
-- (or instant), then the anchor; the @AFTER@ keyword is a token of this
-- node's own 'Anno'.
-- | The quantifier's filter clause — which members of the roll the rule
-- speaks to. Two spellings of one thing (EVERY-EACH-QUANTIFIER-SPEC §13.6,
-- RULED 2026-09-21):
--
-- > EVERY Tenant t IN tenants WHO   t's arrears AT LEAST 1000
-- > EVERY Tenant t IN tenants WHOSE arrears     AT LEAST 1000
--
-- @WHO@ takes a Boolean expression in which the member is named explicitly.
-- @WHOSE@ takes the same expression with one thing filled in for the drafter:
-- the FIRST word of each operand is a field of the cast, and the checker
-- rewrites it to @v's field@ — by POSITION, so no other bare name in the
-- expression changes meaning, and nothing turns on what else is in scope
-- ('L4.TypeCheck.checkQuantifierFilter'). Operands are the top-level @AND@ /
-- @OR@ chain, so the asyndetic operators give the one-constraint-per-line
-- layout for free:
--
-- > WHOSE arrears  AT LEAST 1000
-- >   ... standing EQUALS   "current"
--
-- Anything whose first word is not a field of the cast is refused, naming the
-- cast and its fields and pointing at @WHO@ — which stays the general form.
--
-- The keyword is a token of this node's own 'Anno', as in 'Opening'.
data Filter n
  = Who   Anno (Expr n)
  | Whose Anno (Expr n)
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

-- | The filter's expression, whichever word introduced it. By the time
-- anything downstream of the checker looks, a @WHOSE@ operand's first word
-- has already been rewritten to @v's field@, so the two spellings are one
-- Boolean expression ('L4.TypeCheck.checkQuantifierFilter').
filterExpr :: Filter n -> Expr n
filterExpr = \ case
  Who _ e   -> e
  Whose _ e -> e

data Opening n
  = MkOpening
  { anno :: Anno
  , offset :: Expr n
    -- ^ @d@: a NUMBER (a duration from the anchor), or a DATE (the instant)
  , anchor :: Maybe (Anchor n)
    -- ^ @OF …@, when written (see 'Anchor'); only with a NUMBER offset
  }
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

-- | A line that ends a running part of a contract (UNTIL-SPEC §0), as a heading
-- over the part or, on a ban alone, after it.
data Ending n
  = EndsUpon Anno [EndingAct n] (Maybe (Expr n))
    -- ^ @UNTIL PARTY p DOES a [OR PARTY q DOES b …] [HENCE e]@: ends the part at
    -- the first of these acts
  | EndsOnDay Anno (LastDay n) (Maybe (EndingAct n)) (Maybe (EndingAct n)) (Maybe (Expr n))
    -- ^ @EXPIRES ON day [WHEN notice [UNLESS withdrawal]] [HENCE e]@: ends the
    -- part when that day is over. With a @WHEN@ the day is worked out when the
    -- notice comes, and can name what the notice bound
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

-- | The last day of an @EXPIRES@.
data LastDay n
  = OnDay Anno (Expr n)
    -- ^ @ON day@: a DATE, or a NUMBER on a trace that counts days
  | AfterLength Anno (Expr n)
    -- ^ @AFTER length@: counted from the start of the part or, with a @WHEN@,
    -- from the notice
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

-- | An act that an ending line listens for: @PARTY p DOES a [PROVIDED g]
-- [AFTER …] [WITHIN … or BEFORE …]@.
data EndingAct n
  = MkEndingAct
  { anno   :: Anno
  , actor  :: EndingActor n
  , action :: RAction n
    -- ^ its modal is 'DMay': the line gives a power to end the part, and asks
    -- nobody to use it
  , opens  :: Maybe (Opening n)
  , due    :: Maybe (Deadline n)
    -- ^ until when the power may be used. It does not end the part
  }
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

data EndingActor n
  = OneParty Anno (Expr n)
    -- ^ @PARTY p@
  | AnyParty Anno
    -- ^ @ANY PARTY@: whoever does it
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

-- | An expression as it is meant, with a ban's own @UNTIL@ line read as the heading
-- it stands for.
endedPart :: Expr n -> Expr n
endedPart = \ case
  Regulative ann d | Just line <- d.until -> Ended ann [line] (Regulative ann d {until = Nothing}) Nothing
  e -> e

-- | What follows an ending line's own ending, if it says so itself.
endingHence :: Ending n -> Maybe (Expr n)
endingHence = \ case
  EndsUpon _ _ next      -> next
  EndsOnDay _ _ _ _ next -> next

-- | The acts an ending line listens for, each as the permission it is: for the
-- checks that ask what waits for an event and what follows it. A last day with no
-- notice waits for none. Whoever @ANY PARTY@ is stands there as a literal, which no
-- check reads.
endingPowers :: Ending n -> [Deonton n]
endingPowers = \ case
  EndsUpon _ acts next           -> map (power next) acts
  EndsOnDay _ _ notice back next -> map (power next) (toList notice) <> map (power Nothing) (toList back)
  where
    power hence MkEndingAct {anno, actor, action, opens, due} =
      MkDeonton {anno, subject = subjectOf actor, action, opens, due, until = Nothing, join = Nothing, hence, lest = Nothing}
    subjectOf = \ case
      OneParty ann e -> Party ann e
      AnyParty ann   -> Party ann (Lit ann (StringLit ann "ANY PARTY"))

-- | What this expression itself waits for: a duty, and the acts of a line that ends
-- a part, each as a permission.
waitedFor :: Expr n -> [Deonton n]
waitedFor = \ case
  Ended _ ends _ _ -> concatMap endingPowers ends
  Regulative _ d   -> d : foldMap endingPowers d.until
  _                -> []

-- | What an anchored edge counts from: @WITHIN d OF anchor@ (R-Q7B and
-- R-Q7C, §5.1.1), and since 2026-09-16 @AFTER d OF anchor@ too (§5.1.2).
-- The connective is @OF@ and only @OF@ (R-Q7A).
--
-- The three lifecycle anchors name positions in the life of the ENCLOSING
-- obligation — the one whose @HENCE@ or @LEST@ the anchored obligation is
-- the continuation of:
--
--   * @THE JOIN@ — the instant its join fired: a plain @PARTY@ obligation's
--     completion, a kept @SHANT@'s deadline, a barrier's last completion.
--     Under @HENCE@ this is the default, so naming it is emphasis; under a
--     @SHANT@'s @LEST@ it is the violating act, also the default; under any
--     other @LEST@ the join did not fire, and the checker refuses it (§2.6
--     card A3).
--   * @THE DEADLINE@ — its deadline: the act's @WITHIN@, or under a barrier
--     the @ONCE@ line's when one is written. Under @HENCE@ this is /the cure
--     period runs from when performance fell due/; under @LEST@ it is the
--     default said out loud for every failure but a @SHANT@ violation
--     (§5.2, 2026-09-16), where the default is the violation's stamp and
--     this is the window's end.
--   * @THE ARMING@ — the instant it was entered: /within 30 days of this
--     agreement/. On an obligation with no enclosing one (the top level) it
--     is the obligation's own arming, i.e. the default.
--
-- @THE@ is a keyword; @JOIN@, @DEADLINE@ and @ARMING@ are matched by
-- SPELLING after it and are not reserved — the move @UPON EACH@ makes for
-- @EACH@ — so each constructor's 'Anno' carries its own words and a program
-- may still name a value @DEADLINE@.
--
-- Since 2026-10-24 the three nouns are also VALUES anywhere an expression
-- goes ('Lifecycle', §2.6 card B1), so @OF (THE JOIN PLUS 5)@ and
-- @OF (fromMaybe THE ARMING (RECALL …))@ are the fourth form, an expression,
-- and a bare @OF THE JOIN@ is still the first: two trees with one meaning.
-- Collapsing this type to @Maybe (Expr n)@, which B1 also rules, is not
-- built. A bare noun followed on its own line by an arithmetic operator
-- (@OF THE JOIN PLUS 5@) is read as the expression ('L4.Parser.anchor').
--
-- The fourth form is an expression whose value is an instant: a NUMBER on the
-- trace's own scale (@WITHIN 5 OF closingDate@, a ledger read), or a DATE,
-- which the machine lowers with @DATE_SERIAL@ so that it lands on a
-- date-serial trace's scale. Nothing DECLARES that the trace is on that
-- scale (§5.1.2.1's T1 epoch is not built); what the machine does instead,
-- since 2026-09-16, is refuse to lower a DATE onto a clock that no calendar
-- date has a serial for — an arming instant below @DATE_SERIAL (YMD 1 1 1)@,
-- i.e. every @AT 0@ trace — so that a DATE here, or in an @AFTER@\/@BEFORE@,
-- is never silently a serial in the hundreds of thousands
-- ('L4.EvaluateLazy.Machine.lowerInstant'). A floating trace that starts at
-- 365 or above is not caught: a stated limit, not a check.
data Anchor n
  = AnchorJoin Anno
    -- ^ @OF THE JOIN@
  | AnchorDeadline Anno
    -- ^ @OF THE DEADLINE@
  | AnchorArming Anno
    -- ^ @OF THE ARMING@
  | AnchorAt Anno (Expr n)
    -- ^ @OF e@ — @e@ a NUMBER (an instant on the trace's scale) or a DATE
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

-- | Deontic modal operators for regulative rules
data DeonticModal
  = DMust    -- ^ MUST: Action required (breach if not done)
  | DMay     -- ^ MAY: Action permitted (no breach unless a LEST says so)
  | DMustNot -- ^ MUST NOT / SHANT: Action prohibited (breach if done)
  | DDo      -- ^ DO: Bare action (explicit HENCE/LEST required)
  deriving stock (GHC.Generic, Eq, Ord, Show)
  deriving anyclass (SOP.Generic, NFData)

-- | The @LEST@ that one party's obligation runs (smucclaw/l4-ide#1141; Meng
-- ruled on 2026-12-09 that a written @LEST BREACH@ on a @MUST@ does what
-- leaving the @LEST@ off does).
--
-- A plain @LEST BREACH@, with no @BY@ and no @BECAUSE@, under a @MUST@, a
-- @DO@ or a @SHANT@ runs as if it were not written: the breach names the
-- party, the action it owed and the deadline it missed (or, for a @SHANT@,
-- the act that broke it), exactly as with no @LEST@. Until then it gave a
-- @BREACH@ that named nobody, so the more explicit spelling said less.
-- Extending the ruling's "MUST" to @DO@ and @SHANT@, and the exceptions
-- below, were decided by Claude on 2026-12-09, pending Meng's review.
--
-- A @MAY@ keeps its written @LEST BREACH@, because a @MAY@ with no @LEST@ is
-- @FULFILLED@ when it lapses. Every other @LEST@ runs as written: a
-- @BREACH BY p@, a @BREACH BECAUSE r@, and a @BREACH@ reached through a name,
-- an @IF@, or inside a @RAND@ or @ROR@.
--
-- Where it applies: the evaluator builds every one-party obligation through
-- it, a @PARTY@'s and each member's of a distributive @EVERY@ or an
-- @UPON EACH@ fork ('L4.EvaluateLazy.Machine'). The WASM export's contract
-- extraction (@L4.MLIR.Schema@) applies it too, so that the two would agree;
-- that export leaves a @DEONTIC@ result out of its schema today, so no
-- exported contract reaches the runtime yet. A barrier (@ONCE ALL HAVE@) does not:
-- its @LEST@ belongs to the join and decides whether the group has a failure
-- sentinel at all, and a barrier's bare @LEST BREACH@ naming nobody is
-- EVERY-EACH-QUANTIFIER-SPEC §6.1.1's R-T3, which this leaves standing.
--
-- Every reader of the evaluator's obligation value then agrees: the run, its
-- JSON, @l4 explore@, the step log and the norm log all see no @LEST@. An
-- armed obligation still open when the events run out prints without the
-- @LEST BREACH@, which means the same thing; one not yet reached is still
-- source, and prints as written.
singlePartyLest :: DeonticModal -> Maybe (Expr n) -> Maybe (Expr n)
singlePartyLest modal = \ case
  Just (Breach _ Nothing Nothing) | modal /= DMay -> Nothing
  lest -> lest

data RAction n
  = MkAction
  { anno :: Anno
  , modal :: DeonticModal  -- ^ Which deontic modal was used
  , action :: Pattern n
  , provided :: Maybe (Expr n)
  }
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

data NamedExpr n =
  MkNamedExpr Anno n (Expr n)
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

data Lit =
    NumericLit Anno Rational
  | StringLit  Anno Text
  deriving stock (GHC.Generic, Eq, Ord, Show)
  deriving anyclass (SOP.Generic, NFData)

data Branch n = MkBranch Anno (BranchLhs n) (Expr n)
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

data BranchLhs n =
    When Anno (Pattern n)
  | Otherwise Anno
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

data Pattern n =
    PatVar Anno n
    -- ^ not used during parsing, but after scope-checking
  | PatApp Anno n [Pattern n]
  | PatCons Anno (Pattern n) (Pattern n)
  | PatExpr Anno (Expr n)
  | PatLit Anno Lit
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

-- | A 'Program' is a module with some 'Module's it directly depends on
data Program n
  = MkProgram (Module n) [Module n]

data Module n =
  MkModule Anno NormalizedUri (Section n)
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

-- | A section: its heading name, an optional @AKA@, an optional section-level
-- @GIVEN@ (the /section binder/, R4), and its declarations.
--
-- The @GIVEN@ field sits between the @AKA@ and the declarations because that is
-- source order in both accepted spellings — @\u00a7 NAME [AKA ...] GIVEN ...@ on the
-- heading line, and the taught form on the next line indented past the
-- @\u00a7@. Every hole-order-sensitive traversal ('ToConcreteNodes',
-- @ToSemTokens@) must list it in that position.
data Section n =
  MkSection Anno (Maybe n) (Maybe (Aka n)) (Maybe (GivenSig n)) [TopDecl n]
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)


data TopDecl n =
    Declare   Anno (Declare n)
  | Decide    Anno (Decide n)
  | Assume    Anno (Assume n)
  | Directive Anno (Directive n)
  | Import    Anno (Import n)
  | Section   Anno (Section n)
  | Timezone  Anno (Expr n)       -- ^ @TIMEZONE IS <expr>@ declaration
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

data LocalDecl n =
    LocalDecide Anno (Decide n)
  | LocalAssume Anno (Assume n)
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

-- 'Optics.gplate' goes into every field that has a 'GHC.Generic' instance, so on
-- its way to the expressions in an expression it also went through all the
-- annotations: the type of each node, its names, its tokens. No annotation
-- holds an expression, a rule, a declaration, a directive or an import (see
-- 'Extension'), so a walk that looks for one of those stops at an annotation.
-- It finds the same nodes in the same order, and going over the expressions of a
-- file takes a thirtieth of the time.
--
-- A walk that looks for what annotations do hold ('Name', 'Resolved', 'Type'',
-- 'Anno') has no instance here, and goes through them.
instance {-# OVERLAPPING #-} GPlateInner 'True (Anno_ t e) (Expr n)      where gplateInner _ = pure
instance {-# OVERLAPPING #-} GPlateInner 'True (Anno_ t e) (Decide n)    where gplateInner _ = pure
instance {-# OVERLAPPING #-} GPlateInner 'True (Anno_ t e) (TopDecl n)   where gplateInner _ = pure
instance {-# OVERLAPPING #-} GPlateInner 'True (Anno_ t e) (Directive n) where gplateInner _ = pure
instance {-# OVERLAPPING #-} GPlateInner 'True (Anno_ t e) (Import n)    where gplateInner _ = pure

-- | Given a @'Module' n@, runs a 'foldMap' over all of
-- nodes of the specified type
_foldNodeType
  :: forall nodeType n m
   . (Monoid m, Optics.GPlate (nodeType n) (Module n))
  => (nodeType n -> m) -> Module n -> m
_foldNodeType = Optics.foldMapOf Optics.gplate

-- | Given a @'Module' n@, runs a 'foldMap' over 'Decide's at the toplevel
foldTopLevelDecides
  :: forall n m. (Monoid m) => (Decide n -> m) -> Module n -> m
foldTopLevelDecides = _foldNodeType

-- | Given a @'Module' n@, runs a 'foldMap' over 'TopDecl's at the toplevel
foldTopDecls
  :: forall n m. (Monoid m) => (TopDecl n -> m) -> Module n -> m
foldTopDecls = _foldNodeType

-- | Given a @'Decide' n@, runs a 'foldMap' over *all* 'Decide' nodes
-- within it (including itself *and* nested ones, e.g. in 'Where' clauses).
foldDecides
  :: forall n m. (Monoid m) => (Decide n -> m) -> Decide n -> m
foldDecides = Optics.foldMapOf $ Optics.cosmosOf (Optics.gplate @(Decide n))

-- | Every sub-expression of an expression, the expression itself first and the
-- children in order: the same expressions in the same order as
-- @Optics.cosmosOf (Optics.gplate \@(Expr Resolved))@, found by a walk that takes
-- one level of 'Optics.gplate' at a time.
--
-- Use it where the expression can be large. Counting the nodes of a 13,500-node
-- expression took 1.8 s through 'Optics.cosmosOf' and 0.03 s through this
-- (measured on a 4-core Linux host, 2026-10-19; through 'Optics.cosmosOf' it was
-- 130 microseconds a node at 1,512 nodes and at 13,500, so the cost grows with
-- the size and does not blow up). The passes that key a leaf ("L4.Viz.AtomKey")
-- each walk the whole of its term, and a clause group that takes apart optional
-- inputs reads through to a term that size.
cosmosExpr :: Optics.Fold (Expr Resolved) (Expr Resolved)
cosmosExpr = Optics.folding (\ e -> universe e [])
  where
    universe e rest = e : foldr universe rest (Optics.toListOf (Optics.gplate @(Expr Resolved)) e)

-- | The unique every read of the norm log carries in its marker name
-- (NORM-LOG-SPEC N4b); no definition has it.
normLogReadUnique :: Unique
normLogReadUnique = MkUnique 'r' (-1) (toNormalizedUri (Uri "l4:norm-log-read"))

-- | The mark an evaluated module's environment carries when the module, or one it
-- imports, reads the norm log (legalese/l4-ide#1595). A module that imports one reads the
-- log through it, and the writer is switched on for the importing module's run as well:
-- the evaluation is handed the environment of its imports and not the modules, so the
-- mark travels with it. No definition has this unique.
normLogImportedUnique :: Unique
normLogImportedUnique = MkUnique 'r' (-2) (toNormalizedUri (Uri "l4:norm-log-imported"))

-- | Does the module contain a read of the norm log (NORM-LOG-SPEC N4b)?
-- The norm log writer is switched on for a module that does: a read with the
-- writer off would see an empty log and answer "nothing is outstanding".
--
-- Read from the names alone, through the derived 'Foldable'.
-- Measured on a module of 400 rules whose evaluation allocates 10.7 MB, with
-- the module already forced (jl4-core-test R8, a Linux host, 2026-11-24): a
-- walk over every expression, the way 'cosmosExpr' reads them, allocated
-- 12.0 MB, as much as the evaluation it would have preceded; a walk over the
-- names through 'Optics.gplate', 0.6 MB; this one, 24 bytes.
-- Only the module itself is asked: the evaluation is not given the modules it
-- imports, and sees a read in one of them by the mark its environment carries
-- ('normLogImportedUnique').
moduleReadsNormLog :: Module Resolved -> Bool
moduleReadsNormLog = any (\ r -> getUnique r == normLogReadUnique)

-- | The mark an evaluated module's environment carries when the module, or one it
-- imports, reads the ledger ('moduleReadsLedger'), as 'normLogImportedUnique' is for the
-- norm log. No definition has this unique.
ledgerReadImportedUnique :: Unique
ledgerReadImportedUnique = MkUnique 'r' (-3) (toNormalizedUri (Uri "l4:ledger-read-imported"))

-- | Does the module read the ledger anywhere: @RECALL@, @RECALL ALL@, of the official
-- record, of the actor's own or of another party's? No name marks such a read, so this
-- walks over every expression, which costs what 'moduleReadsNormLog' says: ask it only
-- where the answer is needed.
moduleReadsLedger :: Module Resolved -> Bool
moduleReadsLedger m = not (null [ () | ReadCell {} <- Optics.toListOf (Optics.gplate @(Expr Resolved) Optics.% cosmosExpr) m ])

overImports :: forall nodeType n. (Optics.GPlate (Import n) (nodeType n)) => (Import n -> Import n) -> nodeType n -> nodeType n
overImports = Optics.over Optics.gplate

appFormHead :: Lens' (AppForm n) n
appFormHead = lensVL (\ wrap (MkAppForm ann n ns maka) -> (\ wn -> MkAppForm ann wn ns maka) <$> wrap n)

appFormHeads :: AppForm n -> [n]
appFormHeads (MkAppForm _ann n _ns maka) =
  n :
  case maka of
    Nothing           -> []
    Just (MkAka _ ns) -> ns

appFormArgs :: Lens' (AppForm n) [n]
appFormArgs = lensVL (\ wrap (MkAppForm ann n ns maka) -> (\ wns -> MkAppForm ann n wns maka) <$> wrap ns)

decideBody :: Lens' (Decide n) (Expr n)
decideBody = lens
             (\(MkDecide _ _ (MkAppForm{}) body)       -> body)
             (\(MkDecide dann tys appf _oldBody) body' -> MkDecide dann tys appf body')

updateImport :: Eq n => [(n, NormalizedUri)] -> Import n -> Import n
updateImport imported i@(MkImport ann n _) = case mapMaybe (\(importName, importUri) -> if importName == n then Just importUri else Nothing) imported of
  (u' : _) -> MkImport ann n (Just u')
  [] -> i

moduleTopDecls :: Lens' (Module n) [TopDecl n]
moduleTopDecls = lens
                 (\(MkModule _ _ (MkSection _ _ _ _ decls)) -> decls)
                 (\(MkModule ann nuri (MkSection sann sresolved maka mgiven _oldDecls)) decls ->
                     MkModule ann nuri (MkSection sann sresolved maka mgiven decls))

-- ----------------------------------------------------------------------------
-- Source Annotations
-- ----------------------------------------------------------------------------

-- | One clause of a multi-clause pattern-matching group, as parsed: the
-- clause head name's source range (the warning anchor), the argument
-- patterns, one per column, and what belongs to this clause alone: its head
-- name as written, its @AKA@, and the @\@desc@ (or @\@export@) written
-- above it. A run that the checker turns back into separate definitions
-- ('L4.TypeCheck.separateOverloads') gives each definition its own clause's
-- head, @AKA@ and annotations; a group keeps those of its first clause, and
-- warns about any above a later one ('L4.TypeCheck.checkClauseMatrix').
--
-- DELIBERATELY not 'GHC.Generic' (and hence invisible to @gplate@-based
-- generic traversals): the stored patterns transitively contain @Expr Name@
-- (via 'PatExpr'), so a Generic instance here would splice a Name-pass AST
-- fragment into the generic-representation closure of EVERY annotated node —
-- making polymorphic @gplate \@(Decide n)@ traversals ambiguous (overlapping
-- instances) and monomorphic ones silently descend into annotation extras.
-- Without 'GHC.Generic', optics' @GPlateInner@ treats the field as a leaf.
-- 'NFData' and 'Serialise' are therefore written by hand below.
data PmMatrixClause = MkPmMatrixClause
  { headRange :: Maybe SrcRange
  , patterns  :: [Pattern Name]
  , clauseHead :: Name
    -- ^ the clause's head name, as parsed; an @\@nlg@ written above a later
    -- clause is attached to it ('L4.Parser.ResolveAnnotation')
  , clauseAka :: Maybe (Aka Name)
  , clauseDescs :: [Desc]
    -- ^ every @\@desc@ and @\@export@ written between the clause above and a
    -- later clause, in source order ('L4.Parser.ResolveAnnotation'); a
    -- separated overload keeps one of them, as a definition does
    -- ('L4.Parser.ResolveAnnotation.pickDesc'). The first clause's are the
    -- group's own, as a plain definition's are.
  , clauseNlgs :: [Nlg]
    -- ^ every @\@nlg@ written between the clause above and a later clause, in
    -- source order; the one a separated overload uses is on @clauseHead@
  , bodyRange :: Maybe SrcRange
    -- ^ the range of the clause's body, with a @WHERE@'s definitions and
    -- anything written inside them; an annotation after it and before the next
    -- clause's head is written between the two clauses
    -- ('L4.Parser.ResolveAnnotation')
  }
  deriving stock (Eq, Ord, Show)

instance NFData PmMatrixClause where
  rnf (MkPmMatrixClause r ps h a d n b) = rnf r `seq` rnf ps `seq` rnf h `seq` rnf a `seq` rnf d `seq` rnf n `seq` rnf b


-- | The source clause matrix of a multi-clause pattern-matching group,
-- attached by the parser to the fused Decide's annotation BEFORE
-- 'L4.Parser.matchClauses' lowers the group to nested CONSIDERs (which have
-- no per-clause structure and no source ranges). Consumed once, by the
-- type checker's clause-matrix exhaustiveness analysis
-- ('L4.TypeCheck.checkClauseMatrix'). Stored in the Name pass; the AST
-- Functor does not map into annotation extras, so the Resolved tree still
-- carries the Name-pass patterns — the checker re-resolves them itself
-- (quietly) against the GIVEN column types. Not 'GHC.Generic' — see
-- 'PmMatrixClause'.
data PmMatrix = MkPmMatrix
  { scrutinees :: [Name]          -- ^ column scrutinee names (GIVEN or @input i@)
  , synthesizedScrutinees :: Bool
    -- ^ the group has no GIVEN naming one input per pattern, so 'scrutinees'
    -- are names the desugarer made up ('L4.Parser.generatedName'), which no
    -- source can write, so no suggested clause may use them
  , clauses    :: [PmMatrixClause]
  , catchAll   :: Maybe Int
    -- ^ index of the first clause every one of whose patterns matches
    -- anything ('L4.Syntax.patAlwaysMatchesAs'); the clauses after it are
    -- never tried
  }
  deriving stock (Eq, Ord, Show)

instance NFData PmMatrix where
  rnf (MkPmMatrix s syn cs ca) = rnf s `seq` rnf syn `seq` rnf cs `seq` rnf ca


-- | The multi-clause group a generated node belongs to, as the drafter
-- wrote it: the name its clauses define, and how many clauses there are.
data PmGroup = MkPmGroup
  { groupHead   :: RawName
  , clauseCount :: Int
  }
  deriving stock (GHC.Generic, Eq, Ord, Show)
  deriving anyclass (SOP.Generic, NFData)

-- | Marks a node that 'L4.Parser.matchClauses' generated while lowering a
-- multi-clause group, as opposed to one the drafter wrote. The checker and
-- the evaluator read it so that what they report is about the clauses the
-- drafter wrote, not about the CONSIDERs and local definitions they were
-- compiled to. The mark is on the node itself, never inferred from a name: a
-- drafter can spell any name, and a CONSIDER the drafter wrote inside a
-- clause's body sits in the same generated definition as the ones around it.
data PmSynthetic
  = PmConsider PmGroup Int Bool
    -- ^ a CONSIDER testing one input of the group: its 1-based position, and
    -- whether the group's GIVEN declares that input's type
  | PmFallthrough PmGroup
    -- ^ the local definition holding the clauses not yet tried
  | PmUnreachable PmGroup
    -- ^ the same, after a clause that matches every input, so never used.
    -- Bound only so that its clauses are type-checked; the checker drops it
    -- from what it returns, so nothing downstream ever sees it.
  | PmFieldRead RawName RawName
    -- ^ not from clauses: the CONSIDER that reading a field runs, with the
    -- field and the one constructor that has it. The evaluator makes it when
    -- it reads a DECLARE ('L4.EvaluateLazy.Machine.evalConDecl'), so it is in
    -- no module.
  deriving stock (GHC.Generic, Eq, Ord, Show)
  deriving anyclass (SOP.Generic, NFData)

-- NOTE on serialisation: jl4-service used to cache the checked module in
-- @bundle.cbor@, writing an annotation through 'Serialise Anno' at the bottom
-- of this module, which keeps 'pmSynthetic' and none of the other fields below.
-- It no longer does, and nothing else in this repository uses these instances.
-- If a @SERIALISE_ENABLED@ build breaks on a missing instance here, the fix is
-- to add the instance (see the CPP block at the bottom of this module), not to
-- remove the field.
--
-- NOTE on walks: 'Optics.gplate' does not look in an annotation for an 'Expr', a
-- 'Decide', a 'TopDecl', a 'Directive' or an 'Import' (the 'GPlateInner'
-- instances above). A field that holds one of those needs its instance removed.
data Extension = Extension
  { resolvedInfo :: Maybe Info
  , nlg          :: Maybe Nlg
    -- ^ The rendering to use when no language was asked for. See 'annNlg'.
  , nlgAlts      :: [Nlg]
    -- ^ Further renderings of the same node in OTHER languages. See 'annNlgAlts'.
  , desc         :: Maybe Desc
  , ref          :: Refs
    -- ^ Every @\@ref@ written before this node and after the node before it,
    -- in source order. See 'annRefs'.
  , fixityAnn    :: Maybe Fixity
  , nonassertable :: Maybe Nonassertable
    -- ^ The @\@nonassertable@ annotation above a definition. See 'annNonassertable'.
  , nonassertableOnInputs :: [Nonassertable]
    -- ^ Marks found on a definition's GIVEN lines, each an error the
    -- typechecker raises naming the input; none of them closes the definition.
  , endsBecause  :: Maybe EndsBecause
    -- ^ The @\@ends-because@ annotation above a definition. See 'annEndsBecause'.
  , endsBecauseOnInputs :: [EndsBecause]
    -- ^ Marks found on a definition's GIVEN lines, each an error the
    -- typechecker raises naming the input; none of them vouches for the definition.
  , pmMatrix     :: Maybe PmMatrix
  , mixfixCanonical :: Maybe RawName
    -- ^ The CANONICAL mixfix pattern of the name this node applies, e.g.
    -- @the will _ is duly executed without _@. See 'annMixfixCanonical'.
  , pmSynthetic  :: Maybe PmSynthetic
    -- ^ Set on the nodes a multi-clause group is compiled to. See 'PmSynthetic'.
  , defaultFill :: Maybe DefaultFill
    -- ^ Set on a value the type checker ADDED to a named application, because
    -- the callee declares a @TYPICALLY@ default for an input or field the
    -- site left out. See 'DefaultFill'.
  }
  deriving stock (GHC.Generic, Eq, Ord)
  deriving anyclass (SOP.Generic, NFData)

-- | Written by hand, and NOT derived, so that three fields (the two
-- @\@ends-because@ fields and @defaultFill@) do not appear in it while they
-- are empty. An atomId is the hash of 'show' of
-- a term with its annotations emptied (L4.Viz.AtomKey), and a derived 'show'
-- lists every field, so adding a field to 'Extension' moves every atomId a
-- deployed service has handed out, though no leaf changed (the way 'Refs'
-- avoids it for @ref@). A key only ever sees the empty case, because the
-- annotations are emptied first; a non-empty mark shows as the field it is,
-- last. @defaultFill@ is 'Nothing' on every node the author wrote, and a node
-- that carries a 'DefaultFill' shows it, so two such nodes still differ from
-- the node without one. Every other field is shown exactly as the derived
-- instance showed it, so the keys that existed before @\@ends-because@ did
-- are unmoved: the four atomIds pinned in "QueryPlanSpec" and the keys pinned
-- in "AtomKeyDigestSpec" test that. The next field added to 'Extension' is
-- added here too, and the same two tests say whether it moved anything.
--
-- Decided by Claude 2026-11-21, pending Meng's review: the alternative is the derived instance and a restamp of
-- those pins and of the TS fixture another repository holds (as for
-- @\@nonassertable@, c32814ccb).
instance Show Extension where
  showsPrec d e = showParen (d >= 11) $
    showString "Extension {resolvedInfo = " . showsPrec 0 e.resolvedInfo
    . showString ", nlg = " . showsPrec 0 e.nlg
    . showString ", nlgAlts = " . showsPrec 0 e.nlgAlts
    . showString ", desc = " . showsPrec 0 e.desc
    . showString ", ref = " . showsPrec 0 e.ref
    . showString ", fixityAnn = " . showsPrec 0 e.fixityAnn
    . showString ", nonassertable = " . showsPrec 0 e.nonassertable
    . showString ", nonassertableOnInputs = " . showsPrec 0 e.nonassertableOnInputs
    . showString ", pmMatrix = " . showsPrec 0 e.pmMatrix
    . showString ", mixfixCanonical = " . showsPrec 0 e.mixfixCanonical
    . showString ", pmSynthetic = " . showsPrec 0 e.pmSynthetic
    . (if isJust e.endsBecause then showString ", endsBecause = " . showsPrec 0 e.endsBecause else id)
    . (if null e.endsBecauseOnInputs then id else showString ", endsBecauseOnInputs = " . showsPrec 0 e.endsBecauseOnInputs)
    . (case e.defaultFill of
         Just df -> showString ", defaultFill = " . showsPrec 0 df
         Nothing -> id)
    . showString "}"

-- | The refs a node holds; 'annRefs' reads them as a list.
--
-- A newtype only so that 'show' of an EMPTY one is @Nothing@, as it was when
-- the field was a @Maybe Ref@. An atomId is the hash of 'show' of a term with
-- its annotations emptied (L4.Viz.AtomKey), and 'show' of an 'Extension' lists
-- every field it shows ('Show Extension'), so @ref = []@ where there was
-- @ref = Nothing@ would move every atomId a deployed service has handed out,
-- though no leaf changed. A key only
-- ever sees the empty case, because the annotations are emptied first; a
-- non-empty one shows as the list it is.
newtype Refs = MkRefs [Ref]
  deriving stock (GHC.Generic, Eq, Ord)
  deriving newtype (Semigroup, Monoid, NFData)

instance Show Refs where
  showsPrec _ (MkRefs []) = showString "Nothing"
  showsPrec d (MkRefs rs) = showsPrec d rs


instance Semigroup Extension where
  Extension i1 nlg1 alts1 desc ref1 fix1 na1 nai1 eb1 ebi1 pm1 mx1 syn1 df1 <> Extension i2 nlg2 alts2 desc' ref2 fix2 na2 nai2 eb2 ebi2 pm2 mx2 syn2 df2 =
    Extension (i1 <|> i2) (nlg1 <|> nlg2) (alts1 <> alts2) (desc <|> desc') (ref1 <> ref2) (fix1 <|> fix2) (na1 <|> na2) (nai1 <> nai2) (eb1 <|> eb2) (ebi1 <> ebi2) (pm1 <|> pm2) (mx1 <|> mx2) (syn1 <|> syn2) (df1 <|> df2)

instance Monoid Extension where
  mempty = Extension Nothing Nothing [] Nothing (MkRefs []) Nothing Nothing [] Nothing [] Nothing Nothing Nothing Nothing

-- | Marks a value the type checker put into a named application that the
-- author did not write (TYPICALLY-ONE-BEHAVIOUR-SPEC.md W4 and W5).
--
-- @scaled WITH base IS 10@, where @scaled@ declares @rate IS A NUMBER TYPICALLY 3@,
-- and @Config WITH retries IS 2@, where @Config@ declares
-- @timeout IS A NUMBER TYPICALLY 30@, each check as a COMPLETE application: the
-- checker adds the default as one more named argument, so every consumer of the
-- checked tree (the evaluator, discharge, the exporters, the MLIR lowering) sees
-- every argument and none has to know defaults exist. This mark, on the added
-- value's own annotation, is what says it was added:
--
-- * the printer and the evaluator's @presumed@ report tell it from a value the
--   author wrote. 'L4.Print' leaves it out, so a printed module re-checks to the
--   same fill instead of turning the default into an explicit value; and
--
-- * the evaluator reports it ('L4.EvaluateLazy.Machine.Presumed') the first time
--   the value is forced, because an answer that rests on it rests on a default.
--
-- It sits on the VALUE and not on the 'NamedExpr', because 'L4.Discharge' and
-- the evaluator both reduce a named application to a plain one that carries the
-- values alone.
data DefaultFill = MkDefaultFill
  { owner      :: RawName
    -- ^ The rule or record constructor the site applies.
  , binder     :: RawName
    -- ^ The input or field the default supplies.
  , declaredAt :: Maybe SrcRange
    -- ^ The @TYPICALLY@ that gave the value.
  }
  deriving stock (GHC.Generic, Eq, Ord, Show)
  deriving anyclass (SOP.Generic, NFData)

-- | The mark of an added default, read off the value it sits on. Only the two
-- shapes a default can take are looked at ('L4.TypeCheck.isTypicallyLiteral':
-- a literal, or a nullary constructor), which keeps the test to one constructor
-- check for every other expression.
--
-- A third shape is looked at because the document exporter produces it: it
-- rewrites a whole number of 10,000 or more into the text @12,500@, an 'Inert'
-- node that keeps the annotation of the literal it replaced
-- ('L4.Export.Document.rewriteExpr'), so the mark is still on it.
exprDefaultFill :: Expr n -> Maybe DefaultFill
exprDefaultFill = \ case
  Lit ann _     -> (.extra.defaultFill) ann
  App ann _ []  -> (.extra.defaultFill) ann
  Inert ann _ _ -> (.extra.defaultFill) ann
  _             -> Nothing

-- | A named argument the type checker added, as opposed to one the author wrote.
isDefaultFill :: NamedExpr n -> Bool
isDefaultFill (MkNamedExpr _ _ e) = isJust (exprDefaultFill e)

data Info =
    TypeInfo (Type' Resolved) (Maybe TermKind)
  | KindInfo Kind
  | TypeVariable
  deriving stock (GHC.Generic, Eq, Ord, Show)
  deriving anyclass (SOP.Generic, NFData)

instance Default Extension where
  def = Extension Nothing Nothing [] Nothing (MkRefs []) Nothing Nothing [] Nothing [] Nothing Nothing Nothing Nothing

annoOf :: HasAnno a => Lens' a (Anno' a)
annoOf = lens
  getAnno
  (flip setAnno)

annInfo :: Lens' Anno (Maybe Info)
annInfo = annoExtra % #resolvedInfo

-- | The rendering to reach for when the caller has not asked for a language.
--
-- Its meaning is deliberately UNCHANGED by the arrival of language tags, and
-- that is what keeps the ~28 existing uses correct without being revisited.
-- Every one of them is asking WHICH NODE carries an annotation — two clusters
-- of @foldr (\<|\>) Nothing [...]@ walking a node\'s children — not which
-- language it is in. A tagged annotation that is the only one on its name is
-- therefore found here, exactly as it was before tags existed; a monolingual
-- Hebrew document keeps working without a single reader knowing about tags.
annNlg :: Lens' Anno (Maybe Nlg)
annNlg = #extra % #nlg

-- | The OTHER renderings of this node, one per further language.
--
-- Invariants, established by 'L4.Parser.ResolveAnnotation.addNlg' and relied on
-- by 'nlgFor': every entry has a tag ('nlgLangTag' is 'Just'), no two entries
-- share a tag, and no entry shares a tag with 'annNlg'. A genuine collision —
-- two annotations on one name in the SAME language — is a warning and attaches
-- neither, which is what the whole pre-tag mechanism did for any two.
annNlgAlts :: Lens' Anno [Nlg]
annNlgAlts = #extra % #nlgAlts

-- | Pick the rendering for a requested language, falling back to the default.
--
-- @'nlgFor' 'Nothing'@ is the default rendering, which is what every caller
-- that predates tags wants. @'nlgFor' ('Just' he)@ prefers the @he@ rendering
-- and falls back to the default when there is none — so asking for a language
-- a document does not have yields the document's own wording rather than
-- nothing, which is the behaviour a reader wants from a partial translation.
--
-- The closest rendering wins ('langMatchRank'), so @he@ picks a rendering
-- tagged @he-IL@ when there is no @he@ one, and @he-IL@ picks a @he@ one.
-- Among equally close renderings the first, default first, wins.
nlgFor :: Maybe LangTag -> Anno -> Maybe Nlg
nlgFor Nothing a = view annNlg a
nlgFor (Just want) a =
  case sortOn fst
         [ (rank, n)
         | n <- toList (view annNlg a) <> view annNlgAlts a
         , Just have <- [nlgLangTag n]
         , Just rank <- [langMatchRank want have]
         ] of
    ((_, n) : _) -> Just n
    []           -> view annNlg a

annDesc :: Lens' Anno (Maybe Desc)
annDesc = #extra % #desc

-- | The @\@ref@ citations held by a node: every one written on a line of its
-- own after the node before it and before this one, in source order.
--
-- See 'L4.Parser.ResolveAnnotation.addRefCommentsToAst' for which node holds a
-- ref. Not kept in a bundle: 'Serialise Anno' writes only 'annPmSynthetic'.
annRefs :: Lens' Anno [Ref]
annRefs = #extra % #ref % iso (\(MkRefs rs) -> rs) MkRefs

-- | The ref nearest the node: the last of those it holds, the one written
-- closest above it. What every reader that shows ONE citation per node reads,
-- so a stack of refs shows its bottom one (ruled 2026-10-12, bench "Main Wave
-- Rulings" card R1: in a stack the exporters show the nearest).
annRef :: Getter Anno (Maybe Ref)
annRef = annRefs % to (listToMaybe . reverse)

annFixity :: Lens' Anno (Maybe Fixity)
annFixity = #extra % #fixityAnn

-- | The @\@nonassertable@ annotation written above a definition: a request
-- may not assert this node, its truth must come from its derivation
-- (specs/todo/presumption-assertion/CONTRACT.md §6). Attached by position
-- ('L4.Parser.ResolveAnnotation.addNonassertableCommentsToAst') to the nearest
-- following top-level or section-level construct; the typechecker rejects it on
-- anything that is not a definition.
annNonassertable :: Lens' Anno (Maybe Nonassertable)
annNonassertable = #extra % #nonassertable

-- | The marks found on a definition's GIVEN lines (see 'Extension').
annNonassertableOnInputs :: Lens' Anno [Nonassertable]
annNonassertableOnInputs = #extra % #nonassertableOnInputs

-- | The @\@ends-because <reason>@ annotation written above a definition: its
-- author vouches that the recursion in it ends, and gives the reason a reader
-- can check. Attached by position
-- ('L4.Parser.ResolveAnnotation.addEndsBecauseCommentsToAst') to the nearest
-- following top-level, section-level or WHERE\/LET-local construct; the
-- typechecker rejects it on anything that is not a definition, and rejects an
-- empty reason.
annEndsBecause :: Lens' Anno (Maybe EndsBecause)
annEndsBecause = #extra % #endsBecause

-- | The marks found on a definition's GIVEN lines (see 'Extension').
annEndsBecauseOnInputs :: Lens' Anno [EndsBecause]
annEndsBecauseOnInputs = #extra % #endsBecauseOnInputs

annPmMatrix :: Lens' Anno (Maybe PmMatrix)
annPmMatrix = #extra % #pmMatrix

-- | The canonical mixfix pattern of the name a node applies.
--
-- __Why this is on the Anno and not looked up at print time.__ Name
-- resolution discards the mixfix pattern from the AST the printer sees — a
-- call to @\`the will\` w \`is duly executed without\` n@ arrives as an
-- application of the bare head keyword @the will@, with the interior keyword
-- gone. The typechecker's 'MixfixRegistry' still has it, but the printer is a
-- class with no environment to thread a registry through, and adding one
-- means touching every instance.
--
-- So a pass stamps the pattern onto the nodes that need it before printing,
-- and the printer reads it from the node it is already holding. Same shape as
-- 'annNlg': a fact about a node, recorded on the node.
annMixfixCanonical :: Lens' Anno (Maybe RawName)
annMixfixCanonical = #extra % #mixfixCanonical

-- | Whether a value was added by the checker as a @TYPICALLY@ default. See
-- 'DefaultFill'.
annDefaultFill :: Lens' Anno (Maybe DefaultFill)
annDefaultFill = #extra % #defaultFill

setNlg :: Nlg -> Anno -> Anno
setNlg n a = a & annNlg ?~ n

-- | Attach a default rendering plus the alternatives in other languages.
setNlgs :: Nlg -> [Nlg] -> Anno -> Anno
setNlgs n alts a = a & annNlg ?~ n & annNlgAlts .~ alts

setDesc :: Desc -> Anno -> Anno
setDesc d a = a & annDesc ?~ d

-- | Hold further refs on a node, after any it already has.
addRefs :: [Ref] -> Anno -> Anno
addRefs rs a = a & annRefs %~ (<> rs)

setFixity :: Fixity -> Anno -> Anno
setFixity f a = a & annFixity ?~ f

setNonassertable :: Nonassertable -> Anno -> Anno
setNonassertable n a = a & annNonassertable ?~ n

addNonassertableOnInputs :: [Nonassertable] -> Anno -> Anno
addNonassertableOnInputs ns a = a & annNonassertableOnInputs %~ (<> ns)

setEndsBecause :: EndsBecause -> Anno -> Anno
setEndsBecause e a = a & annEndsBecause ?~ e

addEndsBecauseOnInputs :: [EndsBecause] -> Anno -> Anno
addEndsBecauseOnInputs es a = a & annEndsBecauseOnInputs %~ (<> es)

setPmMatrix :: PmMatrix -> Anno -> Anno
setPmMatrix m a = a & annPmMatrix ?~ m

annPmSynthetic :: Lens' Anno (Maybe PmSynthetic)
annPmSynthetic = #extra % #pmSynthetic

setPmSynthetic :: PmSynthetic -> Anno -> Anno
setPmSynthetic m a = a & annPmSynthetic ?~ m

data TermKind =
    Computable -- ^ a variable with known definition (let or global)
  | Assumed
  | Local -- ^ a local variable (introduced by a lambda or pattern)
  | Constructor
  | Selector
  | ComputedSelector -- ^ a computed field (MEANS clause), behaves like a selector but is derived
  deriving stock (Eq, Ord, Generic, Show)
  deriving anyclass (SOP.Generic, NFData)

type Anno = Anno_ PosToken Extension
type AnnoElement = AnnoElement_ PosToken
type CsnCluster = CsnCluster_ PosToken

-- | The range of the @EXACTLY@ keyword in a pattern's own annotation, if the
-- pattern was written with one.
--
-- A 'PatExpr' does not record whether it came from @EXACTLY e@ or from R2's
-- bare parenthesised @(e)@ — both produce the same node — so the keyword is
-- read back off the concrete syntax. 'L4.Parser.patExpr' is the only production
-- that puts a 'TKExact' into a pattern's own annotation.
--
-- Two callers, for two different jobs: 'L4.TypeCheck.warnDeprecatedExactly'
-- anchors its deprecation warning here, and 'L4.Print.printActionPattern' uses
-- it to decide whether it may print a pinned value WITHOUT the keyword.
exactlyKeywordRange :: Anno -> Maybe SrcRange
exactlyKeywordRange ann =
  listToMaybe
    [ t.range
    | AnnoCsn _ cluster <- ann.payload
    , t <- allClusterTokens cluster
    , t.payload == TKeywords TKExact
    ]

-- | Was the node written with the keyword @OF@ among its own tokens, as in
-- @f OF x@ and not @f x@?
--
-- A pattern is applied to its arguments written either way, and the parser
-- makes the same 'PatApp' of both, with the keyword in its annotation between
-- the holes of the name and of the arguments ('L4.Parser.patApp').
-- 'L4.TypeCheck.patternAsExpr' reads it back off the concrete syntax, to make
-- the application the expression parser makes of each spelling.
ofKeywordWritten :: Anno -> Bool
ofKeywordWritten ann =
  or
    [ t.payload == TKeywords TKOf
    | AnnoCsn _ cluster <- ann.payload
    , t <- allClusterTokens cluster
    ]

newtype L4Syntax a = MkL4Syntax a

instance (GHC.Generic a, GPosition 1 a a Anno Anno) => HasAnno (L4Syntax a) where
  type AnnoToken (L4Syntax a) = PosToken
  type AnnoExtra (L4Syntax a) = Extension

  setAnno ann (MkL4Syntax a) = MkL4Syntax (genericSetAnno ann a)
  getAnno (MkL4Syntax a) = genericGetAnno a

deriving via L4Syntax Name
  instance HasAnno Name
deriving via L4Syntax (Type' n)
  instance HasAnno (Type' n)
deriving via L4Syntax (TypedName n)
  instance HasAnno (TypedName n)
deriving via L4Syntax (OptionallyTypedName n)
  instance HasAnno (OptionallyTypedName n)
deriving via L4Syntax (OptionallyNamedType n)
  instance HasAnno (OptionallyNamedType n)
deriving via L4Syntax (TypeSig n)
  instance HasAnno (TypeSig n)
deriving via L4Syntax (GivenSig n)
  instance HasAnno (GivenSig n)
deriving via L4Syntax (GivethSig n)
  instance HasAnno (GivethSig n)
deriving via L4Syntax (Decide n)
  instance HasAnno (Decide n)
deriving via L4Syntax (AppForm n)
  instance HasAnno (AppForm n)
deriving via L4Syntax (Aka n)
  instance HasAnno (Aka n)
deriving via L4Syntax (Declare n)
  instance HasAnno (Declare n)
deriving via L4Syntax (Assume n)
  instance HasAnno (Assume n)
deriving via L4Syntax (Directive n)
  instance HasAnno (Directive n)
deriving via L4Syntax (Import n)
  instance HasAnno (Import n)
deriving via L4Syntax (TypeDecl n)
  instance HasAnno (TypeDecl n)
deriving via L4Syntax (ConDecl n)
  instance HasAnno (ConDecl n)
deriving via L4Syntax (Expr n)
  instance HasAnno (Expr n)
deriving via L4Syntax (GuardedExpr n)
  instance HasAnno (GuardedExpr n)
deriving via L4Syntax (Deonton n)
  instance HasAnno (Deonton n)
deriving via L4Syntax (Subject n)
  instance HasAnno (Subject n)
deriving via L4Syntax (Join n)
  instance HasAnno (Join n)
deriving via L4Syntax UponEach
  instance HasAnno UponEach
deriving via L4Syntax (Threshold n)
  instance HasAnno (Threshold n)
deriving via L4Syntax (Deadline n)
  instance HasAnno (Deadline n)
deriving via L4Syntax (Opening n)
  instance HasAnno (Opening n)
deriving via L4Syntax (Ending n)
  instance HasAnno (Ending n)
deriving via L4Syntax (EndingAct n)
  instance HasAnno (EndingAct n)
deriving via L4Syntax (EndingActor n)
  instance HasAnno (EndingActor n)
deriving via L4Syntax (LastDay n)
  instance HasAnno (LastDay n)
deriving via L4Syntax (Filter n)
  instance HasAnno (Filter n)
deriving via L4Syntax (Anchor n)
  instance HasAnno (Anchor n)
deriving via L4Syntax (RAction n)
  instance HasAnno (RAction n)
deriving via L4Syntax (Event n)
  instance HasAnno (Event n)
deriving via L4Syntax (NamedExpr n)
  instance HasAnno (NamedExpr n)
deriving via L4Syntax Lit
  instance HasAnno Lit
deriving via L4Syntax (Branch n)
  instance HasAnno (Branch n)
deriving via L4Syntax (BranchLhs n)
  instance HasAnno (BranchLhs n)
deriving via L4Syntax (Pattern n)
  instance HasAnno (Pattern n)
deriving via L4Syntax (Module n)
  instance HasAnno (Module n)
deriving via L4Syntax (Section n)
  instance HasAnno (Section n)
deriving via L4Syntax (TopDecl n)
  instance HasAnno (TopDecl n)
deriving via L4Syntax (LocalDecl n)
  instance HasAnno (LocalDecl n)


-- Generic instance does not apply because we exclude the level.
instance ToConcreteNodes PosToken (Section Name) where
  toNodes (MkSection ann name maka mgiven decls) =
    flattenConcreteNodes ann [toNodes name, toNodes maka, toNodes mgiven, toNodes decls]

deriving anyclass instance ToConcreteNodes PosToken (TopDecl Name)
deriving anyclass instance ToConcreteNodes PosToken (Assume Name)
deriving anyclass instance ToConcreteNodes PosToken (Declare Name)
deriving anyclass instance ToConcreteNodes PosToken (TypeDecl Name)
deriving anyclass instance ToConcreteNodes PosToken (ConDecl Name)
deriving anyclass instance ToConcreteNodes PosToken (Type' Name)
deriving anyclass instance ToConcreteNodes PosToken (TypedName Name)
deriving anyclass instance ToConcreteNodes PosToken (OptionallyTypedName Name)
deriving anyclass instance ToConcreteNodes PosToken (OptionallyNamedType Name)
deriving anyclass instance ToConcreteNodes PosToken (Decide Name)
deriving anyclass instance ToConcreteNodes PosToken (AppForm Name)
deriving anyclass instance ToConcreteNodes PosToken (Aka Name)
deriving anyclass instance ToConcreteNodes PosToken (Expr Name)
deriving anyclass instance ToConcreteNodes PosToken (GuardedExpr Name)
deriving anyclass instance ToConcreteNodes PosToken (Deonton Name)
deriving anyclass instance ToConcreteNodes PosToken (Subject Name)
deriving anyclass instance ToConcreteNodes PosToken (Join Name)
deriving anyclass instance ToConcreteNodes PosToken UponEach
deriving anyclass instance ToConcreteNodes PosToken (Threshold Name)
deriving anyclass instance ToConcreteNodes PosToken (Deadline Name)
deriving anyclass instance ToConcreteNodes PosToken (Opening Name)
deriving anyclass instance ToConcreteNodes PosToken (Ending Name)
deriving anyclass instance ToConcreteNodes PosToken (EndingAct Name)
deriving anyclass instance ToConcreteNodes PosToken (EndingActor Name)
deriving anyclass instance ToConcreteNodes PosToken (LastDay Name)
deriving anyclass instance ToConcreteNodes PosToken (Filter Name)
deriving anyclass instance ToConcreteNodes PosToken (Anchor Name)
-- DeonticModal has no source tokens, so return empty list
instance ToConcreteNodes PosToken DeonticModal where
  toNodes _ = pure []
-- Manual instance for RAction to skip the modal field (which has no source tokens)
instance ToConcreteNodes PosToken (RAction Name) where
  toNodes (MkAction ann _modal action provided) =
    flattenConcreteNodes ann [toNodes action, toNodes provided]
deriving anyclass instance ToConcreteNodes PosToken (LocalDecl Name)
deriving anyclass instance ToConcreteNodes PosToken (NamedExpr Name)
deriving anyclass instance ToConcreteNodes PosToken (Branch Name)
deriving anyclass instance ToConcreteNodes PosToken (BranchLhs Name)
deriving anyclass instance ToConcreteNodes PosToken (Pattern Name)
deriving anyclass instance ToConcreteNodes PosToken (TypeSig Name)
deriving anyclass instance ToConcreteNodes PosToken (GivethSig Name)
deriving anyclass instance ToConcreteNodes PosToken (GivenSig Name)
deriving anyclass instance ToConcreteNodes PosToken (Directive Name)
deriving anyclass instance ToConcreteNodes PosToken (Import Name)

-- Manual instance: the hole-fit order must follow the *source* order of the
-- clauses, which depends on 'atFirst'. @AT ts PARTY p DOES d@ (atFirst) puts
-- the timestamp hole first; @PARTY p DOES d AT ts@ puts it last.
instance ToConcreteNodes PosToken (Event Name) where
  toNodes (MkEvent ann party does ts atFirst) =
    if atFirst
      then flattenConcreteNodes ann [toNodes ts, toNodes party, toNodes does]
      else flattenConcreteNodes ann [toNodes party, toNodes does, toNodes ts]

instance ToConcreteNodes PosToken (Module Name) where
  toNodes (MkModule ann _ secs) = flattenConcreteNodes ann [toNodes secs]

instance ToConcreteNodes PosToken NormalizedUri where
  toNodes _ = pure []

-- Generic instance does not apply because we exclude the level.
instance ToConcreteNodes PosToken (Section Resolved) where
  toNodes (MkSection ann name maka mgiven decls) =
    flattenConcreteNodes ann [toNodes name, toNodes maka, toNodes mgiven, toNodes decls]

deriving anyclass instance ToConcreteNodes PosToken (TopDecl Resolved)
deriving anyclass instance ToConcreteNodes PosToken (Assume Resolved)
deriving anyclass instance ToConcreteNodes PosToken (Declare Resolved)
deriving anyclass instance ToConcreteNodes PosToken (TypeDecl Resolved)
deriving anyclass instance ToConcreteNodes PosToken (ConDecl Resolved)
deriving anyclass instance ToConcreteNodes PosToken (Type' Resolved)
deriving anyclass instance ToConcreteNodes PosToken (TypedName Resolved)
deriving anyclass instance ToConcreteNodes PosToken (OptionallyTypedName Resolved)
deriving anyclass instance ToConcreteNodes PosToken (OptionallyNamedType Resolved)
deriving anyclass instance ToConcreteNodes PosToken (Decide Resolved)
deriving anyclass instance ToConcreteNodes PosToken (AppForm Resolved)
deriving anyclass instance ToConcreteNodes PosToken (Aka Resolved)
deriving anyclass instance ToConcreteNodes PosToken (Expr Resolved)
deriving anyclass instance ToConcreteNodes PosToken (GuardedExpr Resolved)
deriving anyclass instance ToConcreteNodes PosToken (Deonton Resolved)
deriving anyclass instance ToConcreteNodes PosToken (Subject Resolved)
deriving anyclass instance ToConcreteNodes PosToken (Join Resolved)
deriving anyclass instance ToConcreteNodes PosToken (Threshold Resolved)
deriving anyclass instance ToConcreteNodes PosToken (Deadline Resolved)
deriving anyclass instance ToConcreteNodes PosToken (Opening Resolved)
deriving anyclass instance ToConcreteNodes PosToken (Ending Resolved)
deriving anyclass instance ToConcreteNodes PosToken (EndingAct Resolved)
deriving anyclass instance ToConcreteNodes PosToken (EndingActor Resolved)
deriving anyclass instance ToConcreteNodes PosToken (LastDay Resolved)
deriving anyclass instance ToConcreteNodes PosToken (Filter Resolved)
deriving anyclass instance ToConcreteNodes PosToken (Anchor Resolved)
-- Manual instance for RAction to skip the modal field (which has no source tokens)
instance ToConcreteNodes PosToken (RAction Resolved) where
  toNodes (MkAction ann _modal action provided) =
    flattenConcreteNodes ann [toNodes action, toNodes provided]
deriving anyclass instance ToConcreteNodes PosToken (LocalDecl Resolved)
deriving anyclass instance ToConcreteNodes PosToken (NamedExpr Resolved)
deriving anyclass instance ToConcreteNodes PosToken (Branch Resolved)
deriving anyclass instance ToConcreteNodes PosToken (BranchLhs Resolved)
deriving anyclass instance ToConcreteNodes PosToken (Pattern Resolved)
deriving anyclass instance ToConcreteNodes PosToken (TypeSig Resolved)
deriving anyclass instance ToConcreteNodes PosToken (GivethSig Resolved)
deriving anyclass instance ToConcreteNodes PosToken (GivenSig Resolved)
deriving anyclass instance ToConcreteNodes PosToken (Directive Resolved)
deriving anyclass instance ToConcreteNodes PosToken (Import Resolved)
instance ToConcreteNodes PosToken (Module Resolved) where
  toNodes (MkModule ann _ secs) = flattenConcreteNodes ann [toNodes secs]

-- See the 'Event Name' instance: hole-fit order follows the source order of
-- the clauses, which depends on 'atFirst'.
instance ToConcreteNodes PosToken (Event Resolved) where
  toNodes (MkEvent ann party does ts atFirst) = if atFirst
      then flattenConcreteNodes ann [toNodes ts, toNodes party, toNodes does]
      else flattenConcreteNodes ann [toNodes party, toNodes does, toNodes ts]

data Comment = MkComment Anno [Text]
  deriving stock (Show, Eq, Ord, GHC.Generic)
  deriving anyclass (SOP.Generic, NFData)

-- | Natural Language Generation Annotation type.
--
-- A NLG annotation has three distinct states:
--
-- * @Invalid@ 'MkInvalidNlg'.
-- * @Parsed@ 'MkParsedNlg'.
--   A valid annotation which we have processed to figure out the
--   'Name's that occur in it.
-- * @Resolved@ 'MkResolvedNlg'.
--   A resolved annotation is a 'MkParsedNlg' annotation which contained only
--   resolvable 'Name's.
data Nlg =
    MkInvalidNlg Anno
    -- ^ This is an invalid annotation, we failed to parse it further.
    -- This means it likely has mismatching '%' tokens or the 'name' parser failed.
  | MkParsedNlg Anno (Maybe LangTag) [NlgFragment Name]
    -- ^ An annotation where we extracted the 'Name's that are mentioned.
  | MkResolvedNlg Anno (Maybe LangTag) [NlgFragment Resolved]
    -- ^ Same as 'MkParsedNlg', but we have additionally typechecked and resolved the
    -- annotation.
    -- Typechecking merely means we have performed scope checking.
  deriving stock (Show, Eq, Ord, GHC.Generic)
  deriving anyclass (SOP.Generic, NFData)

-- | The language an annotation says its prose is in — the @he@ of @\@nlg:he@ —
-- or 'Nothing' for an untagged one.
--
-- __Why this is a field and not something recovered from the tokens.__ The tag
-- IS in the annotation\'s concrete tokens, as the payload of 'L4.Lexer.TNlgPrefix',
-- because exactprint has to re-emit it. Reading it back from there would make
-- every consumer re-derive a fact the parser already knew, and would tie the
-- meaning of an annotation to the shape of its token stream. A rendering
-- knowing what language it is in is ordinary structure, so it is structure.
--
-- 'MkInvalidNlg' has no tag: the annotation failed to parse, and reporting a
-- language for prose we could not read would be asserting more than we know.
nlgLangTag :: Nlg -> Maybe LangTag
nlgLangTag = \ case
  MkInvalidNlg _      -> Nothing
  MkParsedNlg _ t _   -> t
  MkResolvedNlg _ t _ -> t

-- | The language a module is written in when it does not say (R-M2, Meng
-- 2026-09-17): @en@.
--
-- This is a DEFAULT, not a detection. L4 has no idea what language an
-- annotation is in, and a corpus of Hebrew annotations that declares nothing
-- is labelled @en@ by this and still renders Hebrew — the label is wrong, the
-- output is not. The label starts to matter at fidelity reporting, which is
-- why a module with more than one language is required to declare @\@lang@.
defaultModuleLang :: LangTag
defaultModuleLang = MkLangTag "en"

-- | Give an untagged annotation the module's language.
--
-- Applied once, after parsing, to every annotation the module collected —
-- which is what makes @\@lang he@ mean exactly "tag every herald in this
-- module @:he@", and makes it order-independent: a declaration at the bottom
-- of the file reaches the annotations above it.
withDefaultLang :: LangTag -> Nlg -> Nlg
withDefaultLang lang = \ case
  -- An invalid annotation is left alone: we could not read its prose, so
  -- asserting a language for it would be claiming more than we know.
  n@MkInvalidNlg{}          -> n
  MkParsedNlg a Nothing fs  -> MkParsedNlg a (Just lang) fs
  n@MkParsedNlg{}           -> n
  MkResolvedNlg a Nothing fs -> MkResolvedNlg a (Just lang) fs
  n@MkResolvedNlg{}         -> n

data NlgFragment n
  = MkNlgText Anno Text
  | MkNlgRef  Anno n
  deriving stock (Show, Eq, Ord, GHC.Generic, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

data Ref = MkRef Anno Text
  deriving stock (Show, Eq, Ord, GHC.Generic)
  deriving anyclass (SOP.Generic, NFData)

getRef :: Ref -> Text
getRef (MkRef _ t) = t

-- | The citation itself, without the herald or the angle brackets it was
-- written with and without the spaces and carriage return the lexer keeps.
--
-- For a message that quotes the citation. 'getRef' is not that: it hands back
-- the token as written, @\"\@ref X  \"@ or @\"\<\<X\>\>\"@, because the exact
-- printer reprints it byte for byte. Each exporter that reads a citation
-- strips what it needs from 'getRef' for itself, and not all of them strip
-- the same things, so the stored text stays as it is.
refCitation :: Ref -> Text
refCitation r =
  let stripped = Text.strip (getRef r)
      afterHerald = Text.strip (fromMaybe stripped (Text.stripPrefix "@ref" stripped))
  in case Text.stripPrefix "<<" afterHerald of
       Just inner -> Text.strip (fromMaybe inner (Text.stripSuffix ">>" inner))
       Nothing    -> afterHerald

data Desc = MkDesc Anno Text
  deriving stock (Show, Eq, Ord, GHC.Generic)
  deriving anyclass (SOP.Generic, NFData)

-- | The human-readable text of a @\@desc@, trimmed.
--
-- The lexer keeps the annotation's line verbatim, separator included, because
-- the exact-printer reprints it as @\"\@desc\" <> t@ and must round-trip byte
-- for byte. Every /reader/ of the text wants the sentence, though, so the space
-- after @\@desc@ was surfacing in JSON Schema @description@s, in the deployed
-- function schema and in hovers: every field of the Reg CF wizard was
-- described as @\" Does your company already file …\"@. Trim here, once, rather
-- than at each of the four call sites — and not in the lexer, where it would
-- break exact printing.
getDesc :: Desc -> Text
getDesc (MkDesc _ t) = Text.strip t

-- | A fixity annotation ('@infixl N' / '@infixr N' / '@infix N') attached to
-- the definition of a binary identifier operator. The 'Text' is the raw
-- payload following the herald; it is parsed and validated by the
-- typechecker (see 'L4.TypeCheck'), which gives malformed payloads a proper
-- diagnostic with the annotation's own source range.
data Fixity = MkFixity Anno FixityDirection Text
  deriving stock (Show, Eq, Ord, GHC.Generic)
  deriving anyclass (SOP.Generic, NFData)

getFixityDirection :: Fixity -> FixityDirection
getFixityDirection (MkFixity _ dir _) = dir

getFixityPayload :: Fixity -> Text
getFixityPayload (MkFixity _ _ t) = t

-- | The @\@nonassertable@ mark. It carries nothing but its position: the
-- herald takes no words ('L4.Lexer.nonassertableAnnotation'). Where it
-- landed is which 'Extension' field holds it: 'nonassertable' above a
-- definition, 'nonassertableOnInputs' on one of its GIVEN lines.
data Nonassertable = MkNonassertable Anno
  deriving stock (Show, Eq, Ord, GHC.Generic)
  deriving anyclass (SOP.Generic, NFData)

-- | The @\@ends-because <reason>@ mark: the author vouches that the recursion
-- in the definition below ends, and says why. The 'Text' is the reason as
-- written, with the spacing around it stripped; it is empty when nothing
-- follows the herald, which the typechecker refuses ('L4.TypeCheck',
-- EndsBecauseNeedsReason). Where it landed is which 'Extension' field holds
-- it: 'endsBecause' above a definition, 'endsBecauseOnInputs' on one of its
-- GIVEN lines. What it changes is not decided here: this is the syntax alone.
data EndsBecause = MkEndsBecause Anno Text
  deriving stock (Show, Eq, Ord, GHC.Generic)
  deriving anyclass (SOP.Generic, NFData)

-- | The reason an @\@ends-because@ gives, spacing around it stripped.
getEndsBecauseReason :: EndsBecause -> Text
getEndsBecauseReason (MkEndsBecause _ reason) = reason

deriving via L4Syntax Nlg
  instance HasAnno Nlg
deriving via L4Syntax (NlgFragment n)
  instance HasAnno (NlgFragment n)
deriving via L4Syntax Comment
  instance HasAnno Comment
deriving via L4Syntax Ref
  instance HasAnno Ref
deriving via L4Syntax Desc
  instance HasAnno Desc
deriving via L4Syntax Fixity
  instance HasAnno Fixity
deriving via L4Syntax Nonassertable
  instance HasAnno Nonassertable
deriving via L4Syntax EndsBecause
  instance HasAnno EndsBecause

instance ToConcreteNodes PosToken Comment where
  toNodes (MkComment ann _) = flattenConcreteNodes ann []

deriving anyclass instance ToConcreteNodes PosToken Nlg

instance ToConcreteNodes PosToken n => ToConcreteNodes PosToken (NlgFragment n) where
  toNodes = \ case
    MkNlgText ann _ -> flattenConcreteNodes ann []
    MkNlgRef ann n -> flattenConcreteNodes ann [toNodes n]

-- What the checker wrote on an update has no text.
instance ToConcreteNodes PosToken UpdateTarget where
  toNodes _ = pure []

instance HasSrcRange UpdateTarget where
  rangeOf _ = Nothing

instance ToConcreteNodes PosToken Int where
  toNodes _txt = pure []
  -- TODO: This instance is lossy, i.e., it drops information.
  --
  -- Ints currently appear in two places of the syntax tree:
  --
  -- In types, as inference variables.
  -- In names applications, to store the inferred order of applications.
  --
  -- In both cases, the Ints are only added after scope / type-checking,
  -- and should not be relevant for exact-printing.
  --
  -- We could either be more precise about what occurs in which phase,
  -- or we could also possibly be more precise about the types, and not
  -- use plain Int, but some newtype-wrapped type.

-- Text has no concrete syntax nodes (used in Inert expressions for the string content)
instance ToConcreteNodes PosToken Text where
  toNodes _ = pure []

-- A language tag has no concrete syntax nodes OF ITS OWN, and that is not the
-- same as having no surface. Its surface is the @:he@ inside the @\@nlg:he@
-- herald, which is already one token and already captured by the herald's own
-- lexeme; 'L4.Lexer.displayTokenType' re-emits it from
-- 'L4.Lexer.TNlgPrefix'\'s payload. Handing it a node here would make
-- exactprint emit the tag twice.
instance ToConcreteNodes PosToken LangTag where
  toNodes _ = pure []

instance HasSrcRange LangTag where
  rangeOf _ = Nothing

-- InertContext has no concrete syntax nodes (derived during desugaring)
instance ToConcreteNodes PosToken InertContext where
  toNodes _ = pure []

-- RecallMode has no concrete syntax nodes (the ALL keyword is captured in the
-- surrounding Anno of the RECALL expression, like Record's isOfficial flag)
instance ToConcreteNodes PosToken RecallMode where
  toNodes _ = pure []

-- LifecyclePoint has no concrete syntax nodes: THE and the noun are tokens of
-- the surrounding 'Lifecycle' node's Anno, like RecallMode's ALL.
instance ToConcreteNodes PosToken LifecyclePoint where
  toNodes _ = pure []

-- ReadWord and ReadBranch likewise: their words are tokens of the surrounding
-- 'ReadNorm' node's Anno, and each field is a placeholder hole
-- ('L4.Parser.readNormExpr').
instance ToConcreteNodes PosToken ReadWord where
  toNodes _ = pure []

instance ToConcreteNodes PosToken ReadBranch where
  toNodes _ = pure []

instance HasSrcRange ReadWord where
  rangeOf _ = Nothing

-- The modal and the count of @_@ of a 'ReadNorm' are placeholder holes too:
-- the modal's keyword and the underscores are tokens of the node's own Anno.
instance HasSrcRange DeonticModal where
  rangeOf _ = Nothing

instance HasSrcRange Int where
  rangeOf _ = Nothing

instance HasSrcRange ReadBranch where
  rangeOf _ = Nothing

-- Its field still occupies one holeFit slot ('L4.Parser.lifecycleExpr'
-- emits the placeholder), so the hole needs a range hint: none.
instance HasSrcRange LifecyclePoint where
  rangeOf _ = Nothing

-- The empty-surface payload fields (Bool isOfficial, RecallMode mode) still
-- occupy one holeFit slot in the generic exactprint traversal, so the parser
-- emits a placeholder 'annoHole' for each in field-declaration order (see
-- recordOrCommitExpr / recallExpr). 'annoHole' needs 'HasSrcRange'; an empty
-- field contributes no surface, so its hole-hint range is 'Nothing'.
instance HasSrcRange RecallMode where
  rangeOf _ = Nothing

-- Bool has no concrete syntax nodes (used in Record for the isOfficial flag;
-- the RECORD/COMMIT/ATTEST keyword is already captured in the surrounding Anno)
instance ToConcreteNodes PosToken Bool where
  toNodes _ = pure []

instance HasSrcRange Bool where
  rangeOf _ = Nothing

instance ToConcreteNodes PosToken Name where
  toNodes (MkName ann _) =
    flattenConcreteNodes ann []

instance ToConcreteNodes PosToken Resolved where
  toNodes r =
    toNodes (getActual r)

instance ToConcreteNodes PosToken RawName where
  toNodes _rn = pure []
  -- TODO: This is lossy and should be improved (but we should not need to
  -- exact-print inference variables).

instance ToConcreteNodes PosToken Lit where
  toNodes (NumericLit ann _) =
    flattenConcreteNodes ann []
  toNodes (StringLit ann _) =
    flattenConcreteNodes ann []

deriving anyclass instance HasSrcRange (Module a)
deriving anyclass instance HasSrcRange (Section a)
deriving anyclass instance HasSrcRange (TopDecl a)
deriving anyclass instance HasSrcRange (Assume a)
deriving anyclass instance HasSrcRange (Declare a)
deriving anyclass instance HasSrcRange (TypeDecl a)
deriving anyclass instance HasSrcRange (ConDecl a)
deriving anyclass instance HasSrcRange (Type' a)
deriving anyclass instance HasSrcRange (TypedName a)
deriving anyclass instance HasSrcRange (OptionallyTypedName a)
deriving anyclass instance HasSrcRange (OptionallyNamedType a)
deriving anyclass instance HasSrcRange (Decide a)
deriving anyclass instance HasSrcRange (AppForm a)
deriving anyclass instance HasSrcRange (Aka a)
deriving anyclass instance HasSrcRange (Expr a)
deriving anyclass instance HasSrcRange (GuardedExpr a)
deriving anyclass instance HasSrcRange (Deonton a)
deriving anyclass instance HasSrcRange (Subject a)
deriving anyclass instance HasSrcRange (Join a)
deriving anyclass instance HasSrcRange UponEach
deriving anyclass instance HasSrcRange (Threshold a)
deriving anyclass instance HasSrcRange (Deadline a)
deriving anyclass instance HasSrcRange (Opening a)
deriving anyclass instance HasSrcRange (Ending a)
deriving anyclass instance HasSrcRange (EndingAct a)
deriving anyclass instance HasSrcRange (EndingActor a)
deriving anyclass instance HasSrcRange (LastDay a)
deriving anyclass instance HasSrcRange (Filter a)
deriving anyclass instance HasSrcRange (Anchor a)
deriving anyclass instance HasSrcRange (LocalDecl a)
deriving anyclass instance HasSrcRange (NamedExpr a)
deriving anyclass instance HasSrcRange (Branch a)
deriving anyclass instance HasSrcRange (BranchLhs a)
deriving anyclass instance HasSrcRange (Pattern a)
deriving anyclass instance HasSrcRange (TypeSig a)
deriving anyclass instance HasSrcRange (GivethSig a)
deriving anyclass instance HasSrcRange (GivenSig a)
deriving anyclass instance HasSrcRange (Directive a)
deriving anyclass instance HasSrcRange (RAction a)
deriving anyclass instance HasSrcRange (Event n)
deriving anyclass instance HasSrcRange (Import a)
deriving anyclass instance HasSrcRange Lit
deriving anyclass instance HasSrcRange Name
deriving anyclass instance HasSrcRange Nlg
deriving anyclass instance HasSrcRange Desc
deriving anyclass instance HasSrcRange Fixity
deriving anyclass instance HasSrcRange Nonassertable
deriving anyclass instance HasSrcRange EndsBecause
deriving anyclass instance HasSrcRange (NlgFragment n)
deriving anyclass instance HasSrcRange Comment
deriving anyclass instance HasSrcRange Ref

instance HasSrcRange Resolved where
  rangeOf = rangeOf . getActual

-- | this can be used to get rid of annotations to clean up printing
clearAnno :: GPlate Anno a => a -> a
clearAnno = set (gplate @Anno) emptyAnno

-- ------------------------------------
-- Syntax manipulation
-- ------------------------------------

forall' :: [n] -> Type' n -> Type' n
forall' [] t = t
forall' ns t = Forall emptyAnno ns t

fun_ :: [Type' n] -> Type' n -> Type' n
fun_ [] t = t
fun_ ts t = fun (MkOptionallyNamedType emptyAnno Nothing <$> ts) t

fun :: [OptionallyNamedType n] -> Type' n -> Type' n
fun [] t = t
fun ts t = Fun emptyAnno ts t

app :: n -> [Type' n] -> Type' n
app = TyApp emptyAnno

-- ----------------------------------------------------------------------------
-- Serialise instances (CBOR) for the AST. jl4-service used them for its cache,
-- @bundle.cbor@, and no longer does.
-- ----------------------------------------------------------------------------

#if defined(SERIALISE_ENABLED)
deriving anyclass instance Serialise Name
deriving anyclass instance Serialise RawName
deriving anyclass instance Serialise Unique
deriving anyclass instance Serialise Resolved
deriving anyclass instance Serialise n => Serialise (Type' n)
deriving anyclass instance Serialise n => Serialise (TypedName n)
deriving anyclass instance Serialise n => Serialise (OptionallyTypedName n)
deriving anyclass instance Serialise n => Serialise (OptionallyNamedType n)
deriving anyclass instance Serialise n => Serialise (TypeSig n)
deriving anyclass instance Serialise n => Serialise (GivenSig n)
deriving anyclass instance Serialise n => Serialise (GivethSig n)
deriving anyclass instance Serialise n => Serialise (Decide n)
deriving anyclass instance Serialise n => Serialise (AppForm n)
deriving anyclass instance Serialise n => Serialise (Aka n)
deriving anyclass instance Serialise n => Serialise (Declare n)
deriving anyclass instance Serialise n => Serialise (Assume n)
deriving anyclass instance Serialise n => Serialise (Directive n)
deriving anyclass instance Serialise n => Serialise (Event n)
deriving anyclass instance Serialise n => Serialise (Import n)
deriving anyclass instance Serialise n => Serialise (TypeDecl n)
deriving anyclass instance Serialise n => Serialise (ConDecl n)
deriving anyclass instance Serialise n => Serialise (Expr n)
deriving anyclass instance Serialise InertContext
deriving anyclass instance Serialise RecallMode
deriving anyclass instance Serialise LifecyclePoint
deriving anyclass instance Serialise ReadWord
deriving anyclass instance Serialise ReadBranch
deriving anyclass instance Serialise UpdateTarget
deriving anyclass instance Serialise n => Serialise (GuardedExpr n)
deriving anyclass instance Serialise n => Serialise (Deonton n)
deriving anyclass instance Serialise n => Serialise (Subject n)
deriving anyclass instance Serialise n => Serialise (Join n)
deriving anyclass instance Serialise UponEach
deriving anyclass instance Serialise n => Serialise (Threshold n)
deriving anyclass instance Serialise n => Serialise (Deadline n)
deriving anyclass instance Serialise n => Serialise (Opening n)
deriving anyclass instance Serialise n => Serialise (Ending n)
deriving anyclass instance Serialise n => Serialise (EndingAct n)
deriving anyclass instance Serialise n => Serialise (EndingActor n)
deriving anyclass instance Serialise n => Serialise (LastDay n)
deriving anyclass instance Serialise n => Serialise (Filter n)
deriving anyclass instance Serialise n => Serialise (Anchor n)
deriving anyclass instance Serialise DeonticModal
deriving anyclass instance Serialise n => Serialise (RAction n)
deriving anyclass instance Serialise n => Serialise (NamedExpr n)
deriving anyclass instance Serialise Lit
deriving anyclass instance Serialise n => Serialise (Branch n)
deriving anyclass instance Serialise n => Serialise (BranchLhs n)
deriving anyclass instance Serialise n => Serialise (Pattern n)
deriving anyclass instance Serialise n => Serialise (Module n)
deriving anyclass instance Serialise n => Serialise (Section n)
deriving anyclass instance Serialise n => Serialise (TopDecl n)
deriving anyclass instance Serialise n => Serialise (LocalDecl n)
deriving anyclass instance Serialise SrcPos
deriving anyclass instance Serialise SrcRange
-- 'PmMatrixClause' and 'PmMatrix' are deliberately non-Generic (see their
-- definitions), so their instances are written by hand, via tuples.
instance Serialise PmMatrixClause where
  encode (MkPmMatrixClause r ps h a d n b) = encode (r, ps, h, a, (d, n, b))
  decode = (\ (r, ps, h, a, (d, n, b)) -> MkPmMatrixClause r ps h a d n b) <$> decode
instance Serialise PmMatrix where
  encode (MkPmMatrix s syn cs ca) = encode (s, syn, cs, ca)
  decode = (\ (s, syn, cs, ca) -> MkPmMatrix s syn cs ca) <$> decode
deriving anyclass instance Serialise PmGroup
deriving anyclass instance Serialise PmSynthetic
-- | An annotation holds the concrete tokens, the source range and what the
-- checker found, which the IDE needs and an evaluator does not, so this
-- encoding keeps only 'pmSynthetic', the mark on the nodes a multi-clause group
-- is compiled to. The evaluator reads that mark to say which rule has no clause
-- for an input ("No clause of `price` matches these inputs";
-- 'L4.EvaluateLazy.Machine.matchBranches'). A module read back from
-- jl4-service's @bundle.cbor@ without the mark reported a CONSIDER that the
-- drafter never wrote; jl4-service no longer writes that file. An unmarked
-- node still costs one byte, as the @()@ that used to stand for every
-- annotation did.
instance Serialise Anno where
  encode = encode . view annPmSynthetic
  decode = (\ m -> emptyAnno & annPmSynthetic .~ m) <$> decode
deriving anyclass instance Serialise Extension
deriving anyclass instance Serialise DefaultFill
deriving anyclass instance Serialise Info
deriving anyclass instance Serialise TermKind
deriving anyclass instance Serialise LangTag
deriving anyclass instance Serialise Nlg
deriving anyclass instance Serialise n => Serialise (NlgFragment n)
deriving anyclass instance Serialise Comment
deriving anyclass instance Serialise Ref
deriving anyclass instance Serialise Refs
deriving anyclass instance Serialise Desc
deriving anyclass instance Serialise Fixity
deriving anyclass instance Serialise Nonassertable
deriving anyclass instance Serialise EndsBecause
deriving anyclass instance Serialise FixityDirection
#endif

