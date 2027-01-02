-- | When two conditions of a rule are one: the identity that @l4 verify@ reads
-- every rule, every call and every case by.
module L4.Analysis.Identity
  ( AtomKey (..)
  , atomKey
  , steadyBuiltins
  , steadyNames
  , holdsFunction
  , holding
  , Reading
  , newReading
  , countingFrom
  , tellNamesApart
  , wasToldApart
  , identityOf
  ) where

import Base
import qualified Data.Map.Strict as Map
import qualified Data.Map.Lazy as LazyMap
import qualified Data.Set as Set
import Optics (gplate, toListOf, traverseOf)

import L4.Annotation
import L4.Syntax
import qualified L4.Transform as Transform
import qualified L4.TypeCheck as TC

-- | The identity of a condition ('identityOf').
data AtomKey
  = KTerm !(Expr Resolved)
  | KOccurrence !Int !(Expr Resolved)
    -- ^ a condition that is not known to have one value all through a run: which
    -- occurrence it is, and its term
  deriving stock (Eq, Ord, Show)

-- | A term with every annotation cleared, and every name replaced by what it
-- refers to, so that the same proposition written twice is one key, and two
-- propositions that print alike but read different names are two.
atomKey :: Expr Resolved -> AtomKey
atomKey = KTerm . fmap bare . clearAnno

-- | A name as a key holds it: what it refers to, with no text. A name that
-- 'tellNamesApart' or 'identityOf' gave keeps its text, so that two conditions
-- with one key read the same in a report.
bare :: Resolved -> Resolved
bare r = case r of
  OutOfScope {} -> r
  _ | wasToldApart r -> Def u (MkName emptyAnno (rawName (getOriginal r)))
    | otherwise -> Def u (MkName emptyAnno (NormalName ""))
 where
  u = getUnique r

-- | Is this a name that 'tellNamesApart' gave?
wasToldApart :: Resolved -> Bool
wasToldApart r = (getUnique r).moduleUri == given

-- | The module that the names given here are said to be from. No file is it.
given :: NormalizedUri
given = toNormalizedUri (Uri "l4:told-apart")

-- | What has been met so far of one rule, in all its tests, its cases and the
-- rules it calls. One 'Reading' goes through them all.
data Reading = Reading
  { rdKnown  :: Unique -> Bool
    -- ^ does this name, which nothing in the rule binds, stand for one value all
    -- through a run?
  , rdSteady :: !(Set Unique)
    -- ^ the names given here that do
  , rdGiven  :: !(Map Meaning Unique)
  , rdCount  :: !Int
    -- ^ how many conditions, and names with a value of their own, were met
  }

-- | What a name stands for, where that can be told from the text.
data Meaning
  = Matched !(Expr Resolved) ![Place]
    -- ^ what a @WHEN@ takes from this value, at this place
  | Own !Int
    -- ^ a value of its own
  deriving stock (Eq, Ord, Show)

-- | A field of a constructor, or the first or the rest of a list.
type Place = (Maybe Unique, Int)

-- | The start of a reading, given which names stand for one value all through a
-- run: the inputs, where they do, and 'steadyNames'.
newReading :: (Unique -> Bool) -> Reading
newReading known = Reading { rdKnown = known, rdSteady = Set.empty, rdGiven = Map.empty, rdCount = 0 }

-- | The second reading, counting from where the first is: for drawing once more
-- what was drawn from there, with one part changed, so that the rest has the
-- identity it had.
countingFrom :: Reading -> Reading -> Reading
countingFrom from rd = rd { rdCount = from.rdCount }

-- | The identity of a condition, and its number in the reading.
--
-- __Two conditions have one identity only if, for every input, they have the same
-- value at the moment when each is worked out in that run.__ When in doubt they
-- are two: a formula with two conditions for one is only easier to satisfy, so
-- @l4 verify@ then says less, and nothing false.
--
-- So the rule is a list of what is allowed ('steady', 'steadyBuiltins' and
-- 'steadyNames'), and not of what is forbidden. A condition that is built from
-- nothing else has the same value whenever it is worked out, and its identity is
-- its term, with the names compared by what they refer to. Every other condition
-- has an identity of its own each time it is met. The count runs through the
-- whole rule, its tests, its cases and its calls. The term is part of the
-- identity all the same, so that the condition with a part of it changed is
-- another condition.
--
-- One name can come to stand for several values, since the definitions and rules
-- that a rule calls are put in place of the calls, each as often as it is called.
-- So a name that is bound in the condition itself is numbered by its place: two
-- copies of one @CONSIDER@ over one value are one condition. A name that is bound
-- outside it is the one that 'tellNamesApart' gave it, which every rule goes
-- through before it is drawn.
--
-- A solver is given the same terms, so it cannot take two names for one either.
identityOf :: Expr Resolved -> State Reading (Int, AtomKey)
identityOf e = state \rd ->
  let n = rd.rdCount
      key = if isSteady rd e then KTerm (term e) else KOccurrence n (term e)
   in ((n, key), rd { rdCount = n + 1 })

isSteady :: Reading -> Expr Resolved -> Bool
isSteady rd = steady InCondition \u -> u `Set.member` rd.rdSteady || rd.rdKnown u

----------------------------------------------------------------------------
-- What has one value all through a run
----------------------------------------------------------------------------

-- | Where an expression is read.
data Standing
  = InCondition
    -- ^ a condition. A definition that is still in place there is not read: the
    -- ones that can be put in place were, and what is left calls itself.
  | InRule
    -- ^ the body of a rule, which is a function of what it is given
  deriving stock Eq

-- | Does this expression have the same value whenever it is worked out in a run,
-- given which of the names that it does not bind itself do?
--
-- Each form of the language is named here, and a new one does not compile until
-- somebody says which it is. What is not surely steady is not: see 'identityOf'.
steady :: Standing -> (Unique -> Bool) -> Expr Resolved -> Bool
steady standing known = go Set.empty
 where
  go :: Set Unique -> Expr Resolved -> Bool
  go bound = \case
    Lit _ _ -> True
    Inert _ _ _ -> True
    And _ a b -> both a b
    Or _ a b -> both a b
    Implies _ a b -> both a b
    Not _ a -> here a
    Equals _ a b -> both a b
    Leq _ a b -> both a b
    Geq _ a b -> both a b
    Lt _ a b -> both a b
    Gt _ a b -> both a b
    Plus _ a b -> both a b
    Minus _ a b -> both a b
    Times _ a b -> both a b
    DividedBy _ a b -> both a b
    Modulo _ a b -> both a b
    Percent _ a -> here a
    Concat _ es -> all here es
    AsString _ a -> here a
    Cons _ a b -> both a b
    List _ es -> all here es
    IfThenElse _ a b c -> all here [a, b, c]
    MultiWayIf _ rows e -> all row rows && here e
    Consider _ e branches -> here e && all branch branches
    Proj _ e field -> name field && here e
    App _ r es -> name r && all here es
    -- a name below zero is a section's input that the call supplies
    AppNamed _ r es order -> name r && maybe False (all (>= 0)) order && all named es
    Lam _ sig e -> go (binding (definedIn sig)) e
    Where _ e ds -> standing == InRule && definitions ds e
    LetIn _ ds e -> standing == InRule && definitions ds e
    -- it refuses every time, for the same reason
    Refuse _ a -> here a
    -- made over, asked of the record or the world, or part of a contract
    Update {} -> False
    ReadCell {} -> False
    ReadNorm {} -> False
    Record {} -> False
    Fetch {} -> False
    Post {} -> False
    Env {} -> False
    Event {} -> False
    Regulative {} -> False
    RAnd {} -> False
    ROr {} -> False
    Ended {} -> False
    Breach {} -> False
    Lifecycle {} -> False
    Phrase {} -> False
   where
    here = go bound
    both a b = here a && here b
    name r = let u = getUnique r in u `Set.member` bound || known u
    binding rs = bound <> Set.fromList (map getUnique rs)
    named (MkNamedExpr _ _ e) = here e
    row (MkGuardedExpr _ test e) = both test e
    branch (MkBranch _ lhs e) = case lhs of
      When _ p -> pattern p && go (binding (definedIn p)) e
      Otherwise _ -> here e
    pattern = \case
      PatVar _ _ -> True
      PatApp _ c ps -> name c && all pattern ps
      PatCons _ p q -> pattern p && pattern q
      PatExpr _ e -> here e
      PatLit _ _ -> True
    definitions ds e = all (definition within) ds && go within e
     where within = binding (concatMap declaredBy ds)
  definition within = \case
    LocalDecide _ (MkDecide _ (MkTypeSig _ sig _) (MkAppForm _ _ args _) e) ->
      go (within <> Set.fromList (map getUnique (args <> definedIn sig))) e
    LocalAssume _ _ -> False

-- | The built-in functions that give the same answer whenever they are asked:
-- those on numbers, texts, BOOLEANs, lists, dates and times of day. None of them
-- reads the clock, the time zone, the record or the network, or gives what its
-- type asks for, as @JSONDECODE@ does.
steadyBuiltins :: Set Unique
steadyBuiltins = Set.fromList $
  [ TC.andUnique, TC.orUnique, TC.impliesUnique, TC.notUnique, TC.equalsUnique, TC.consUnique
  , TC.plusUnique, TC.minusUnique, TC.timesUnique, TC.divideUnique, TC.moduloUnique, TC.exponentUnique
  , TC.isIntegerUnique, TC.roundUnique, TC.ceilingUnique, TC.floorUnique, TC.truncUnique
  , TC.sqrtUnique, TC.lnUnique, TC.log10Unique
  , TC.sinUnique, TC.cosUnique, TC.tanUnique, TC.asinUnique, TC.acosUnique, TC.atanUnique
  , TC.stringLengthUnique, TC.toUpperUnique, TC.toLowerUnique, TC.trimUnique, TC.containsUnique
  , TC.startsWithUnique, TC.endsWithUnique, TC.indexOfUnique, TC.splitUnique, TC.charAtUnique
  , TC.substringUnique, TC.replaceUnique, TC.toStringUnique, TC.toNumberUnique
  , TC.toDateUnique, TC.dateFromTextUnique, TC.dateSerialUnique, TC.dateFromSerialUnique, TC.dateFromDMYUnique
  , TC.dateDayUnique, TC.dateMonthUnique, TC.dateYearUnique
  , TC.toTimeUnique, TC.timeValueFractionUnique, TC.timeHourUnique, TC.timeMinuteUnique, TC.timeSecondUnique
  , TC.timeToSerialUnique, TC.timeFromSerialUnique, TC.timeFromHMSUnique
  ] <> TC.ltUniques <> TC.leqUniques <> TC.gtUniques <> TC.geqUniques

-- | The names of these modules that stand for one value, or for one function,
-- all through a run: the built-in functions of 'steadyBuiltins', constructors,
-- stored fields, and each rule, computed fields among them, whose body is steady
-- by the same test. With 'True' the inputs of a section, which are given, and
-- what is ASSUMEd, are among them, except what can be, or hold, a function ('holdsFunction').
--
-- A rule is taken to be steady until something in it is not, so one that calls
-- itself can be.
steadyNames :: [(TC.EntityInfo, Section Resolved)] -> Set Unique -> Bool -> Unique -> Bool
steadyNames modules sectionInputs givens = \u -> plain u || u `Set.member` steadyRules
 where
  info = Map.unions (map fst modules)
  functionIn = holdsFunction info
  plain u = u `Set.member` steadyBuiltins || case Map.lookup u info of
    Just (_, TC.KnownTerm ty _) | u `Set.member` sectionInputs -> givens && not (functionIn ty)
    Just (_, TC.KnownTerm ty kind) -> case kind of
      Constructor -> True
      Selector -> True
      Assumed -> givens && not (functionIn ty)
      Computable -> False
      ComputedSelector -> False
      Local -> False
    _ -> False
  rules = Map.fromList
    [ (getUnique name, (steady InRule known e, Transform.callees e))
    | (_, root) <- modules
    , MkDecide _ (MkTypeSig _ sig _) form@(MkAppForm _ _ args _) e <- toListOf (gplate @(Decide Resolved)) root
    , let own = Set.fromList (map getUnique (args <> definedIn sig))
          known u = u `Set.member` own || u `Map.member` rules || plain u
    , name <- appFormHeads form
    ]
  steadyRules = Map.keysSet rules `Set.difference` grow (Map.keysSet (Map.filter (not . fst) rules))
  grow changing =
    let more = changing <> Map.keysSet (Map.filter (not . Set.disjoint changing . snd) rules)
     in if more == changing then changing else grow more

-- | Can a value of this type be a function, or hold one: in a field of a record
-- or a choice, in a list or a @MAYBE@, or because the type is left open? What a
-- function gives can differ from one call to the next, since it may read the
-- record. A type that is not known here is taken to hold one.
holdsFunction :: TC.EntityInfo -> Type' Resolved -> Bool
holdsFunction = holding True (const False)

-- | 'holdsFunction', and what it says of a type that is left open or not known;
-- or one of these types.
holding :: Bool -> (Unique -> Bool) -> TC.EntityInfo -> Type' Resolved -> Bool
holding unknown sought info = go Set.empty
 where
  -- given the types that are being looked into, and those that stand for an
  -- input of a type, which is looked at where the type is used
  go :: Set Unique -> Type' Resolved -> Bool
  go seen = \case
    Type _ -> False
    Fun _ args result -> not (null args) || go seen result
    Forall _ vars ty -> go (foldr (Set.insert . getUnique) seen vars) ty
    InfVar {} -> unknown
    TyApp _ n args -> sought u || any (go seen) args || (u `Set.notMember` seen && within (Set.insert u seen) u)
     where u = getUnique n
  within seen u = case Map.lookup u info of
    Just (_, TC.KnownType _ params body) ->
      let seen' = foldr (Set.insert . getUnique) seen params
       in any (go seen') body || any (go seen') (Map.findWithDefault [] u parts)
    _ -> unknown
  -- what each type is built from, by its constructors
  parts = Map.fromListWith (<>)
    [ (getUnique t, [ty'])
    | (_, TC.KnownTerm ty Constructor) <- Map.elems info
    , (args, TyApp _ t _) <- [built ty]
    , ty' <- args ]
  built = \case
    Forall ann vars ty -> let (args, result) = built ty in (map (Forall ann vars) args, result)
    Fun _ args result -> ([ ty | MkOptionallyNamedType _ _ ty <- args ], result)
    result -> ([], result)

----------------------------------------------------------------------------
-- Terms
----------------------------------------------------------------------------

-- | The term, with the names bound in it numbered by their place.
term :: Expr Resolved -> Expr Resolved
term e = fmap bare (evalState (naming numbered (clearAnno e)) 0)
 where
  numbered = Naming { matched = \_ -> traverse (const next), other = next }
  next = state \n -> (MkUnique 'n' n given, n + 1)

-- | The expression with each name that is bound in it told apart from the same
-- name in another copy, where the two can have different values. What a @WHEN@
-- takes from one value at one place has one name, if that value is the same
-- whenever it is worked out. Every other name that is bound here has a name of
-- its own in each copy, and a condition that reads one is one with no other.
tellNamesApart :: Expr Resolved -> State Reading (Expr Resolved)
tellNamesApart = naming Naming
  { matched = \value places -> gets (`isSteady` value) >>= \case
      True -> for places \place -> do
        u <- meaning (Matched (term value) place)
        u <$ modify' \rd -> rd { rdSteady = Set.insert u rd.rdSteady }
      False -> traverse (const own) places
  , other = own
  }
 where
  meaning m = state \rd -> case Map.lookup m rd.rdGiven of
    Just u -> (u, rd)
    Nothing ->
      let u = MkUnique 'v' (Map.size rd.rdGiven) given
       in (u, rd { rdGiven = Map.insert m u rd.rdGiven })
  own = meaning . Own =<< state (\rd -> (rd.rdCount, rd { rdCount = rd.rdCount + 1 }))

----------------------------------------------------------------------------
-- Giving names
----------------------------------------------------------------------------

-- | The names in scope that were given another name, and that name.
type Names = Map Unique Unique

-- | How the names that an expression binds are given.
data Naming m = Naming
  { matched :: Expr Resolved -> [[Place]] -> m [Unique]
    -- ^ by a @WHEN@: given what it matches, and where in it each is
  , other   :: m Unique
    -- ^ by anything else: a function's input, or a local definition
  }

-- | Give each name that the expression binds a name, and use it wherever that
-- name is in scope.
naming :: Monad m => Naming m -> Expr Resolved -> m (Expr Resolved)
naming how = go Map.empty
 where
  go names = \case
    App ann r es -> App ann (renamed names r) <$> traverse (go names) es
    Consider ann value branches -> do
      value' <- go names value
      Consider ann value' <$> traverse (branch names value') branches
    Lam ann sig body -> do
      names' <- inputs names (definedIn sig)
      Lam ann (allRenamed names' sig) <$> go names' body
    Where ann body locals -> do
      (names', locals') <- grouped names locals
      (\body' -> Where ann body' locals') <$> go names' body
    LetIn ann locals body -> do
      (names', locals') <- grouped names locals
      LetIn ann locals' <$> go names' body
    e | null shell -> traverseOf (gplate @(Expr Resolved)) (go names) e
      | otherwise -> do
          names' <- inputs names (definedIn shell)
          parts <- traverse (go names') (toListOf (gplate @(Expr Resolved)) e)
          pure (evalState (traverseOf (gplate @(Expr Resolved)) (const nextPart) (allRenamed names' shell)) parts)
      where
        -- the expression without those within it
        shell = set (gplate @(Expr Resolved)) blank e
  nextPart = state \case
    x : rest -> (x, rest)
    [] -> (blank, [])

  branch names value (MkBranch ann lhs body) = case lhs of
    When ann' p -> do
      let bound = places p
      names' <- extend names (map fst bound) <$> how.matched value (map snd bound)
      lhs' <- When ann' <$> patterned names names' p
      MkBranch ann lhs' <$> go names' body
    Otherwise _ -> MkBranch ann lhs <$> go names body
  places = \case
    PatVar _ r -> [(r, [])]
    PatApp _ c ps -> within (Just (getUnique c)) ps
    PatCons _ p q -> within Nothing [p, q]
    PatExpr {} -> []
    PatLit {} -> []
  within c ps = [ (r, (c, i) : place) | (i, p) <- zip [0 ..] ps, (r, place) <- places p ]
  patterned names names' = \case
    PatVar ann r -> pure (PatVar ann (renamed names' r))
    PatApp ann c ps -> PatApp ann (renamed names c) <$> traverse (patterned names names') ps
    PatCons ann p q -> PatCons ann <$> patterned names names' p <*> patterned names names' q
    PatExpr ann e -> PatExpr ann <$> go names e
    p@PatLit {} -> pure p

  grouped names locals = do
    let declared = concatMap declaredBy locals
    names' <- inputs names declared
    (names',) <$> traverse (definition names') locals
  definition names = \case
    LocalDecide ann (MkDecide ann' sig (MkAppForm ann'' n args aka) body) -> do
      names' <- inputs names (args <> definedIn sig)
      LocalDecide ann . MkDecide ann' (allRenamed names' sig) (allRenamed names' (MkAppForm ann'' n args aka)) <$> go names' body
    LocalAssume ann a -> pure (LocalAssume ann (allRenamed names a))

  inputs names rs = extend names rs' <$> traverse (const how.other) rs'
   where rs' = nubOrdOn getUnique rs

  extend names rs us = LazyMap.union (LazyMap.fromList (zip (map getUnique rs) us)) names

-- | The names that a local definition defines.
declaredBy :: LocalDecl Resolved -> [Resolved]
declaredBy = \case
  LocalDecide _ (MkDecide _ _ form _) -> appFormHeads form
  LocalAssume _ (MkAssume _ _ form _ _) -> appFormHeads form

-- | The names that it gives, leaving out those in the types of its annotations.
definedIn :: Foldable f => f Resolved -> [Resolved]
definedIn x = [ r | r@Def {} <- toList x ]

allRenamed :: Functor f => Names -> f Resolved -> f Resolved
allRenamed names = fmap (renamed names)

renamed :: Names -> Resolved -> Resolved
renamed names r = maybe r (`referTo` r) (Map.lookup (getUnique r) names)

-- | The name, read as another.
referTo :: Unique -> Resolved -> Resolved
referTo u = \case
  Def _ n -> Def u n
  Ref n _ o -> Ref n u o
  OutOfScope _ n -> OutOfScope u n

blank :: Expr Resolved
blank = Inert emptyAnno "" InertCtxNone
