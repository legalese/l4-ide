{-# LANGUAGE CPP #-}
{-# LANGUAGE TypeFamilies #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE UndecidableInstances #-}
{-# LANGUAGE PatternSynonyms #-}
{-# OPTIONS_GHC -Wno-orphans #-}
module L4.Syntax where

import Base
import L4.Annotation
import L4.Lexer (LangTag (..), PosToken (..), TokenType (TKeywords), TKeywords (TKExact, TKOf), langMatchRank)
import L4.Parser.SrcSpan (SrcPos, SrcRange (..))

#if defined(SERIALISE_ENABLED)
import L4.Instances.Serialise ()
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

-- | As 'rawNameToText', dropping any section qualification.
--
-- 'rawNameToText' joins the section path with @.@, which is right inside L4 and
-- wrong wherever a name is compared with a library's own spelling: the date
-- literal check in "L4.Nlg" asks whether a call is daydate's @Date@, and a call
-- written through a section qualifier is still that function.
unqualifiedRawNameToText :: RawName -> Text
unqualifiedRawNameToText (QualifiedName _ n) = n
unqualifiedRawNameToText rn                  = rawNameToText rn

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
  MkTypedName Anno n (Type' n) (Maybe (Expr n))
  -- ^ Nothing = stored field, Just expr = computed field (MEANS clause)
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

data OptionallyTypedName n =
  MkOptionallyTypedName Anno n (Maybe (Type' n))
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
  MkAssume Anno (TypeSig n) (AppForm n) (Maybe (Type' n))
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
  | AppNamed   Anno n [NamedExpr n] (Maybe [Int]) -- we store the order of arguments during type checking
  | Phrase     Anno [Expr n]
    -- ^ Two or more items written one after another, as parsed: names,
    -- literals, brackets and fields, and last perhaps a block such as @IF@.
    -- Which names are words of mixfix rules, and so which calls the phrase
    -- makes, depends on scope, so the type checker decides it
    -- ('L4.TypeCheck.Phrase'). No checked expression is a 'Phrase'.
  | IfThenElse Anno (Expr n) (Expr n) (Expr n)
  | MultiWayIf Anno [GuardedExpr n] (Expr n)
  | Regulative Anno (Deonton n)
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
  | Concat     Anno [Expr n] -- string concatenation
  | AsString   Anno (Expr n) -- type coercion to string
  | Breach     Anno (Maybe (Expr n)) (Maybe (Expr n))  -- BREACH [BY party] [BECAUSE reason]
  | Refuse     Anno (Expr n)
    -- ^ @REFUSE "message"@: the model declines to answer. Evaluating a
    -- 'Refuse' raises a refusal: a determinate outcome that is neither a value,
    -- nor an evaluation error, nor an unknown fact the boundary can supply, and
    -- that no rule in the language can observe or convert into an answer.
    --
    -- The message is parsed as a literal (see 'L4.Parser.refuse') and checked
    -- against STRING, so a refusal's reason is statically known. That keeps the
    -- payload out of the machine's frame stack, so a refusal needs no 'Frame',
    -- and keeps a per-reason static analysis possible.
  | Inert      Anno Text InertContext  -- ... "inert text" - grammatical scaffolding with context-aware evaluation
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

-- | Context for inert element evaluation.
-- Inert elements evaluate to the identity for their containing boolean operator.
data InertContext
  = InertCtxAnd   -- ^ In AND context, evaluates to True (AND identity)
  | InertCtxOr    -- ^ In OR context, evaluates to False (OR identity)
  | InertCtxNone  -- ^ Default context, evaluates to True
  deriving stock (GHC.Generic, Eq, Ord, Show)
  deriving anyclass (SOP.Generic, NFData)

pattern Var :: Anno -> n -> Expr n
pattern Var ann n = App ann n []

data GuardedExpr n =
  MkGuardedExpr Anno (Expr n) (Expr n)
  deriving stock (GHC.Generic, Eq, Ord, Show, Functor, Foldable, Traversable)
  deriving anyclass (SOP.Generic, NFData)

-- | A Deonton (from Greek δέον "duty" + -on) is the atomic unit of normative content.
-- It represents a deontic position: what a party must, may, or must not do.
-- The name parallels physics terminology (electron, photon) to suggest a fundamental particle
-- of deontic logic. Encompasses obligations, permissions, and prohibitions.
--
-- Structure: PARTY ... MUST/MAY/SHANT ... BEFORE ... HENCE ... LEST
data Deonton n
  = MkDeonton
  { anno :: Anno
  , party :: Expr n
  , action :: RAction n
  , due :: Maybe (Expr n)
  , hence :: Maybe (Expr n)
  , lest :: Maybe (Expr n)
  }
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

data Section n =
  MkSection Anno (Maybe n) (Maybe (Aka n)) [TopDecl n]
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

-- | Given a @'Module' n@, runs a 'foldMap' over every 'Import' in it: those at
-- the top of the file and those under a § heading.
foldImports
  :: forall n m. (Monoid m) => (Import n -> m) -> Module n -> m
foldImports = _foldNodeType

-- | The files named by the IMPORTs at the top of a module, before its first §
-- heading, once 'updateImport' has resolved them. What they bring in is in
-- scope in the whole file; what an IMPORT under a heading brings in, only in
-- that section.
topImportUris :: Module n -> [NormalizedUri]
topImportUris = foldTopDecls topImport
  where
    topImport (Import _ (MkImport _ _ (Just u))) = [u]
    topImport _ = []

-- | The IMPORTs under the § headings of a module, each with the name of the
-- heading it is under, in the order of the file.
sectionImportDecls :: Module n -> [(Maybe n, Import n)]
sectionImportDecls (MkModule _ _ (MkSection _ _ _ decls)) = concatMap inSection decls
  where
    inSection = \ case
      Section _ (MkSection _ heading _ ds) -> [ (heading, i) | Import _ i <- ds ] <> concatMap inSection ds
      _ -> []

-- | The IMPORTs whose names are in scope at a position: those at the top of
-- the file, then those of each section the position is in, from the outermost
-- in. A section runs from its heading to the next heading that is not under
-- it, so the empty lines after its last definition are in it as well.
importsInScopeAt :: SrcPos -> Module n -> [Import n]
importsInScopeAt pos (MkModule _ _ sec) = go sec
  where
    go (MkSection _ _ _ decls) =
      [ i | Import _ i <- decls ]
        <> maybe [] go (listToMaybe [ s | Section _ s <- reverse decls, startsBy pos s ])

    startsBy p s = maybe False (\ r -> r.start <= p) (rangeOf s)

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
-- Use it where the expression can be large: counting the nodes of a
-- 13,500-node expression took 1.8 s through 'Optics.cosmosOf' and 0.03 s
-- through this.
cosmosExpr :: Optics.Fold (Expr Resolved) (Expr Resolved)
cosmosExpr = Optics.folding (\ e -> universe e [])
  where
    universe e rest = e : foldr universe rest (Optics.toListOf (Optics.gplate @(Expr Resolved)) e)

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
                 (\(MkModule _ _ (MkSection _ _ _ decls)) -> decls)
                 (\(MkModule ann nuri (MkSection sann sresolved maka _oldDecls)) decls ->
                     MkModule ann nuri (MkSection sann sresolved maka decls))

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

-- NOTE on serialisation: jl4-service's AST cache (@bundle.cbor@) writes an
-- annotation through 'Serialise Anno' at the bottom of this module, which
-- keeps 'pmSynthetic' and none of the other fields below, so 'pmMatrix'
-- never reaches the cache. A change to 'PmSynthetic' or 'PmGroup' changes the
-- shape of every cached bundle: one written before the change fails to decode
-- and is recompiled from source, which is the cache's normal versioning
-- behaviour. 'Extension' still derives 'Serialise', so every field's type
-- needs an instance (see the CPP block at the bottom of this module).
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
  , pmMatrix     :: Maybe PmMatrix
  , pmSynthetic  :: Maybe PmSynthetic
    -- ^ Set on the nodes a multi-clause group is compiled to. See 'PmSynthetic'.
  }
  deriving stock (GHC.Generic, Eq, Ord, Show)
  deriving anyclass (SOP.Generic, NFData)

-- | The refs a node holds; 'annRefs' reads them as a list.
--
-- A newtype only so that 'show' of an EMPTY one is @Nothing@ and not @[]@, the
-- spelling this change was carried over with from @unstable@. The text is
-- visible only where an 'Extension' is shown raw: @l4 run --json@ on
-- @ok/assumes.l4@, @ok/elem.l4@ and @ok/lazytrace-exception.l4@ prints
-- @ref = Nothing@ in the value of the error. No atomId on @main@ depends on
-- it: 'L4.Viz.Ladder.generateAtomId' hashes the function, the printed label
-- and the input refs, and not an 'Anno'. Ruling R6 (2026-10-12) removes the
-- newtype; that has not landed (specs/done/REF-ANNOTATION-SPEC.md).
newtype Refs = MkRefs [Ref]
  deriving stock (GHC.Generic, Eq, Ord)
  deriving newtype (Semigroup, Monoid, NFData)

instance Show Refs where
  showsPrec _ (MkRefs []) = showString "Nothing"
  showsPrec d (MkRefs rs) = showsPrec d rs


instance Semigroup Extension where
  Extension i1 nlg1 alts1 desc ref1 pm1 syn1 <> Extension i2 nlg2 alts2 desc' ref2 pm2 syn2 =
    Extension (i1 <|> i2) (nlg1 <|> nlg2) (alts1 <> alts2) (desc <|> desc') (ref1 <> ref2) (pm1 <|> pm2) (syn1 <|> syn2)

instance Monoid Extension where
  mempty = Extension Nothing Nothing [] Nothing (MkRefs []) Nothing Nothing

data Info =
    TypeInfo (Type' Resolved) (Maybe TermKind)
  | KindInfo Kind
  | TypeVariable
  deriving stock (GHC.Generic, Eq, Ord, Show)
  deriving anyclass (SOP.Generic, NFData)

instance Default Extension where
  def = Extension Nothing Nothing [] Nothing (MkRefs []) Nothing Nothing

annoOf :: HasAnno a => Lens' a (Anno' a)
annoOf = lens
  getAnno
  (flip setAnno)

annInfo :: Lens' Anno (Maybe Info)
annInfo = annoExtra % #resolvedInfo

-- | The rendering to reach for when the caller has not asked for a language.
--
-- Its meaning is deliberately UNCHANGED by the arrival of language tags, and
-- that is what keeps the existing uses correct without being revisited. Every
-- one of them is asking WHICH NODE carries an annotation — walking a node's
-- children — not which language it is in. A tagged annotation that is the only
-- one on its name is therefore found here, exactly as it was before tags
-- existed; a monolingual Hebrew document keeps working without a single reader
-- knowing about tags.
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

-- | The @\@ref@ citations held by a node: every one written after the node
-- before it and before this one, in source order.
--
-- See 'L4.Parser.ResolveAnnotation.addRefCommentsToAst' for which node holds a
-- ref. Not kept in a bundle: 'Serialise Anno' writes only the unit.
annRefs :: Lens' Anno [Ref]
annRefs = #extra % #ref % iso (\(MkRefs rs) -> rs) MkRefs

-- | The ref nearest the node: the last of those it holds, the one written
-- closest above it. What every reader that shows ONE citation per node reads,
-- so a stack of refs shows its bottom one (ruled 2026-10-12: in a stack the
-- exporters show the nearest).
annRef :: Getter Anno (Maybe Ref)
annRef = annRefs % to (listToMaybe . reverse)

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

annPmMatrix :: Lens' Anno (Maybe PmMatrix)
annPmMatrix = #extra % #pmMatrix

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
  toNodes (MkSection ann name maka decls) =
    flattenConcreteNodes ann [toNodes name, toNodes maka, toNodes decls]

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
  toNodes (MkSection ann name maka decls) =
    flattenConcreteNodes ann [toNodes name, toNodes maka, toNodes decls]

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
-- IS in the annotation's concrete tokens, as the payload of 'L4.Lexer.TNlgPrefix',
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

-- | The language a module is written in when it does not say (ruled
-- 2026-09-17): @en@.
--
-- This is a DEFAULT, not a detection. L4 has no idea what language an
-- annotation is in, and a corpus of Hebrew annotations that declares nothing
-- is labelled @en@ by this and still renders Hebrew — the label is wrong, the
-- output is not. The label shows in @l4 render@'s document language.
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
-- printer reprints it byte for byte.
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

getDesc :: Desc -> Text
getDesc (MkDesc _ t) = t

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

instance ToConcreteNodes PosToken Comment where
  toNodes (MkComment ann _) = flattenConcreteNodes ann []

deriving anyclass instance ToConcreteNodes PosToken Nlg

instance ToConcreteNodes PosToken n => ToConcreteNodes PosToken (NlgFragment n) where
  toNodes = \ case
    MkNlgText ann _ -> flattenConcreteNodes ann []
    MkNlgRef ann n -> flattenConcreteNodes ann [toNodes n]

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
-- 'L4.Lexer.TNlgPrefix''s payload. Handing it a node here would make
-- exactprint emit the tag twice.
instance ToConcreteNodes PosToken LangTag where
  toNodes _ = pure []

instance HasSrcRange LangTag where
  rangeOf _ = Nothing

-- InertContext has no concrete syntax nodes (derived during desugaring)
instance ToConcreteNodes PosToken InertContext where
  toNodes _ = pure []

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
deriving anyclass instance Serialise n => Serialise (GuardedExpr n)
deriving anyclass instance Serialise n => Serialise (Deonton n)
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
-- checker found, which the IDE needs and an evaluator does not, so a bundle
-- keeps only 'pmSynthetic', the mark on the nodes a multi-clause group is
-- compiled to. The evaluator reads that mark to say which rule has no clause
-- for an input ("No clause of `price` matches these inputs";
-- 'L4.EvaluateLazy.Machine.matchBranches'). A module read back from
-- jl4-service's @bundle.cbor@ without the mark reports a CONSIDER that the
-- drafter never wrote. An unmarked node still costs one byte, as the @()@ that
-- used to stand for every annotation did. A bundle written before the mark
-- was kept does not decode, and the service then recompiles from source.
instance Serialise Anno where
  encode = encode . view annPmSynthetic
  decode = (\ m -> emptyAnno & annPmSynthetic .~ m) <$> decode
deriving anyclass instance Serialise Extension
deriving anyclass instance Serialise Info
deriving anyclass instance Serialise TermKind
deriving anyclass instance Serialise LangTag
deriving anyclass instance Serialise Nlg
deriving anyclass instance Serialise n => Serialise (NlgFragment n)
deriving anyclass instance Serialise Comment
deriving anyclass instance Serialise Ref
deriving anyclass instance Serialise Refs
deriving anyclass instance Serialise Desc
#endif

