-- | What the lowering of "L4.Prove.Lower" can see of a program, and the sort
-- the solver is given for each L4 type.
--
-- No type is refused. A type with parameters (@LIST OF NUMBER@, @MAYBE DATE@,
-- a @DECLARE@ with a @GIVEN@) is one datatype for each set of parameters it is
-- used at. A type the solver has no counterpart for (a function, an
-- obligation) is 'SOther': its values can be held, passed on and told apart, and
-- nothing else is known of them, so a record with such a field is still a
-- record, and a field no rule reads never stands in the way.
module L4.Prove.Types
  ( ProveEnv (..)
  , mkProveEnv
  , atTime
  , FileZone (..)
  , clocksOf
  , TypeDef (..)
  , assumesReadBy
  , Sort (..)
  , hole
  , sortOf
  , joinSort
  , bindParams
  , ctorsOfSort
  , sortName
  , nameOf
  , buildValue
  ) where

import Base
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.Text as Text
import qualified Data.Time as Time
import qualified Optics

import L4.Analysis.Identity (holding)
import L4.Annotation (emptyAnno)
import L4.Print (tryLoadTZPure)
import L4.Syntax
import L4.TypeCheck.Types (EntityInfo)
import qualified L4.TypeCheck.Environment as TC

----------------------------------------------------------------------------
-- What the lowering can see
----------------------------------------------------------------------------

-- | The definitions an obligation may reach: the module's own and every
-- imported module's, keyed by 'Unique'.
data ProveEnv = ProveEnv
  { peDecides  :: !(Map Unique (Decide Resolved))
  , peAssumes  :: !(Map Unique (Assume Resolved))
  , peTypes    :: !(Map Unique TypeDef)
  , peCtors    :: !(Map Unique (Unique, Resolved))
    -- ^ constructor → its type, and itself
  , peSels     :: !(Map Unique (Unique, Unique, Int))
    -- ^ field selector → its type, its constructor, and its position
  , peEntities :: !EntityInfo
  , peTimezone :: !FileZone
    -- ^ the time zone the file sets, by which TODAY and CURRENTTIME are read off
    -- the clock
  , peNow :: !(Maybe Time.UTCTime)
    -- ^ the time that NOW is, where it is not any time ('atTime')
  , peComparable :: !(Type' Resolved -> Bool)
    -- ^ whether EQUALS gives a value for any two values of this type: not for
    -- functions and contracts, nor for what holds one, nor for a type left open
  , peFunctions :: !(Type' Resolved -> Bool)
    -- ^ whether a value of this type is a function or a contract, or holds one,
    -- what is left open in it aside
  , peOtherwise :: !Bool
    -- ^ whether a day that a month does not have is counted the other way than
    -- the rules count it ('L4.Prove.Lower.Counted')
  }

-- | The program at this time: NOW is then one time, and TODAY one day.
atTime :: Time.UTCTime -> ProveEnv -> ProveEnv
atTime now penv = penv { peNow = Just now }

-- | The time zone that a file sets, if it does: it may be written in a way that
-- is not worked out here, or be none that there is.
data FileZone = NoZone | Zone !Text | UnclearZone
  deriving stock (Eq, Show)

-- | The time zone of a moment that names none: the file's, or UTC.
clocksOf :: ProveEnv -> Maybe Text
clocksOf penv = case penv.peTimezone of
  NoZone -> Just "Etc/UTC"
  Zone zone -> Just zone
  UnclearZone -> Nothing

-- | A type's parameters, and what it stands for.
data TypeDef
  = Synonym [Unique] (Type' Resolved)
  | Choices Resolved [Unique] [(Resolved, [(Maybe Resolved, Type' Resolved)])]
    -- ^ its name, and each constructor with its fields

-- | ... of a file, which comes first, and those it imports.
mkProveEnv :: [Module Resolved] -> EntityInfo -> ProveEnv
mkProveEnv mods entities = ProveEnv
  { peDecides = decides
  , peAssumes = Map.fromList
      [ (getUnique r, a)
      | m <- mods
      , a@(MkAssume _ _ (MkAppForm _ r _ _) _ _) <- _foldNodeType (: []) m
      ]
  , peTypes = types
  , peCtors = Map.fromList
      [ (getUnique c, (u, c)) | (u, Choices _ _ cs) <- Map.toList types, (c, _) <- cs ]
  , peSels = Map.fromList
      [ (getUnique f, (u, getUnique c, i))
      | (u, Choices _ _ cs) <- Map.toList types
      , (c, fs) <- cs
      , (i, (Just f, _)) <- zip [0 ..] fs
      ]
  , peEntities = entities
  , peComparable = not . holding True (== TC.contractUnique) entities
  , peFunctions = holding False (== TC.contractUnique) entities
  , peTimezone = case nubOrd [ zoneIn e | MkModule _ _ top <- take 1 mods, Timezone _ e <- declarations top ] of
      [] -> NoZone
      [Just zone] | isJust (tryLoadTZPure zone) -> Zone zone
      _ -> UnclearZone
  , peNow = Nothing
  , peOtherwise = False
  }
 where
  decides = Map.fromList
    [ (getUnique r, d)
    | m <- mods
    , d@(MkDecide _ _ (MkAppForm _ r _ _) _) <- foldTopLevelDecides (: []) m
    ]
  -- written out, or by the name of a text, as those of the timezone library:
  -- the evaluator takes no other
  zoneIn = \case
    Lit _ (StringLit _ zone) -> Just zone
    App _ r [] | Just (MkDecide _ _ _ (Lit _ (StringLit _ zone))) <- Map.lookup (getUnique r) decides -> Just zone
    _ -> Nothing
  declarations (MkSection _ _ _ _ ds) = concatMap (\case Section _ inner -> declarations inner; d -> [d]) ds
  types = Map.fromList (builtinTypes <> concatMap declared mods)
  declared m =
    [ (getUnique r, def)
    | MkDeclare _ (MkTypeSig _ (MkGivenSig _ givens) _) (MkAppForm _ r args _) td <- _foldNodeType (: []) m
    , let params = case map getUnique args of
            [] -> [ getUnique g | MkOptionallyTypedName _ g _ _ <- givens ]
            as -> as
          field (MkTypedName _ f ty _ _) = (Just f, ty)
          stored fs = [ f | f@(MkTypedName _ _ _ _ Nothing) <- fs ]
          def = case td of
            SynonymDecl _ ty -> Synonym params ty
            RecordDecl _ mc fs -> Choices r params [(fromMaybe r mc, map field (stored fs))]
            EnumDecl _ cds -> Choices r params [ (c, map field fs) | MkConDecl _ c fs <- cds ]
            OpaqueDecl _ -> Choices r params []
    ]

-- | The types with constructors that no file declares.
builtinTypes :: [(Unique, TypeDef)]
builtinTypes =
  [ (TC.listUnique, Choices TC.listRef [TC.aUnique] [(TC.emptyRef, []), (TC.consRef, [a, unnamed (listOf TC.aRef)])])
  , (TC.maybeUnique, Choices TC.maybeRef [TC.aUnique] [(TC.nothingRef, []), (TC.justRef, [a])])
  , (TC.eitherUnique, Choices TC.eitherRef [TC.aUnique, TC.bUnique] [(TC.leftRef, [a]), (TC.rightRef, [unnamed (var TC.bRef)])])
  ]
 where
  a = unnamed (var TC.aRef)
  unnamed ty = (Nothing, ty)
  var r = TyApp emptyAnno r []
  listOf v = TyApp emptyAnno TC.listRef [var v]

-- | The @ASSUME@s that an expression reads, through every definition it
-- reaches. This is the syntactic handle on what an @#ASSERT@ is about: an
-- @#ASSERT@ is a proof obligation because of what it reads, not because
-- evaluating it happened to get stuck.
--
-- A section @GIVEN@ that 'L4.Discharge.dischargeModule' has made an input of a
-- rule keeps the name of its @ASSUME@. In that rule the name is the input, and
-- is not read from outside; a call that leaves the input out reads the @ASSUME@
-- ('unsuppliedBy'). No rule that was written has an @ASSUME@ for an input.
assumesReadBy :: ProveEnv -> Expr Resolved -> [Unique]
assumesReadBy env e0 = go Set.empty Set.empty [(Set.empty, e0)] []
 where
  go _ _ [] acc = reverse acc
  go seenD seenA ((own, e) : es) acc =
    let refs = [ u | r <- toList e, let u = getUnique r, not (Set.member u own) ] <> unsuppliedBy env e
        newA = [ u | u <- refs, Map.member u env.peAssumes, not (Set.member u seenA) ]
        newD = nubOrd [ u | u <- refs, Map.member u env.peDecides, not (Set.member u seenD) ]
        bodies =
          [ (Set.fromList (map getUnique ps), b)
          | u <- newD, Just (MkDecide _ _ (MkAppForm _ _ ps _) b) <- [Map.lookup u env.peDecides] ]
    in go (seenD <> Set.fromList newD) (seenA <> Set.fromList newA) (es <> bodies) (reverse (nubOrd newA) <> acc)

-- | The @ASSUME@s that are inputs of a rule, at the calls in an expression
-- that do not give them: a call from a file other than the rule's, which was
-- checked before the rule had the input, is given what the root has.
unsuppliedBy :: ProveEnv -> Expr Resolved -> [Unique]
unsuppliedBy env e0 =
  [ u
  | e <- Optics.toListOf (Optics.cosmosOf (Optics.gplate @(Expr Resolved))) e0
  , (r, given) <- call e
  , Just (MkDecide _ _ (MkAppForm _ _ ps _) _) <- [Map.lookup (getUnique r) env.peDecides]
  , u <- map getUnique (drop given ps)
  , Map.member u env.peAssumes ]
 where
  call = \case
    App _ r args -> [(r, length args)]
    Var _ r -> [(r, 0)]
    AppNamed _ r args _ -> [(r, length args)]
    Proj _ _ f -> [(f, 1)]
    _ -> []

----------------------------------------------------------------------------
-- Sorts
----------------------------------------------------------------------------

data Sort
  = SBool
  | SReal
    -- ^ a NUMBER: an L4 number is an exact rational
  | SDate
    -- ^ the number @DATE_SERIAL@ gives it, a whole one
  | SText
    -- ^ a STRING, by its place in the order of all strings
  | SOther !Text
    -- ^ a type nothing is known of, by name, as a place in an order
  | SData !Unique ![Sort]
    -- ^ a datatype, at these parameters
  deriving stock (Eq, Ord, Show)

-- | The sort of what no value has been seen of: the entries of @EMPTY@.
hole :: Sort
hole = SOther ""

-- | The sort of a type, given the sorts of the type variables in scope.
sortOf :: ProveEnv -> Map Unique Sort -> Type' Resolved -> Sort
sortOf env = go (32 :: Int)
 where
  go n sub = \case
    TyApp _ r args
      | null args, Just s <- Map.lookup u sub -> s
      | u == TC.booleanUnique -> SBool
      | u == TC.numberUnique  -> SReal
      | u == TC.stringUnique  -> SText
      | u == TC.dateUnique    -> SDate
      -- a type that holds itself at ever larger parameters has no end
      | n > 0, Just def <- Map.lookup u env.peTypes -> case def of
          Synonym ps ty -> go (n - 1) (Map.fromList (zip ps sorts)) ty
          Choices _ ps _ | length ps == length args -> SData u sorts
          _ -> SOther (nameOf r)
      | otherwise -> SOther (nameOf r)
     where
      u = getUnique r
      sorts = map (go (n - 1) sub) args
    Fun {}    -> SOther "FUNCTION"
    Forall {} -> SOther "FUNCTION"
    InfVar {} -> hole
    Type {}   -> SOther "TYPE"

-- | What two terms of one L4 type are together, where each may leave out the
-- parameters it holds no value of.
joinSort :: Sort -> Sort -> Sort
joinSort a b
  | a == hole = b
  | b == hole = a
  | SData u as <- a, SData v bs <- b, u == v, length as == length bs = SData u (zipWith joinSort as bs)
  | otherwise = a

-- | What a field's type says of its datatype's parameters, given the sort of
-- the value it holds.
bindParams :: Set Unique -> Type' Resolved -> Sort -> Map Unique Sort
bindParams params ty srt = case ty of
  TyApp _ r [] | Set.member (getUnique r) params -> Map.singleton (getUnique r) srt
  TyApp _ r args | SData u ss <- srt, u == getUnique r, length args == length ss ->
    Map.unionsWith joinSort (zipWith (bindParams params) args ss)
  _ -> Map.empty

-- | The constructors of a datatype's sort, each with its fields' names and
-- sorts.
ctorsOfSort :: ProveEnv -> Sort -> [(Resolved, [(Maybe Resolved, Sort)])]
ctorsOfSort env = \case
  SData u ss | Just (Choices _ ps cs) <- Map.lookup u env.peTypes ->
    let sub = Map.fromList (zip ps ss)
     in [ (c, [ (f, sortOf env sub ty) | (f, ty) <- fs ]) | (c, fs) <- cs ]
  _ -> []

-- | A sort as its L4 type is written.
sortName :: ProveEnv -> Sort -> Text
sortName env = go False
 where
  go inner = \case
    SBool -> "BOOLEAN"
    SReal -> "NUMBER"
    SDate -> "DATE"
    SText -> "STRING"
    SOther "" -> "TYPE"
    SOther t -> t
    SData u ss ->
      let n = case Map.lookup u env.peTypes of
            Just (Choices r _ _) -> nameOf r
            _ -> "?"
          whole | u == TC.maybeUnique = n <> " " <> args
                | otherwise = n <> " OF " <> args
          args = Text.intercalate ", " (map (go True) ss)
       in if null ss then n else if inner then "(" <> whole <> ")" else whole

nameOf :: Resolved -> Text
nameOf = nameToText . getOriginal

-- | The L4 expression that builds a value with this constructor. A list whose
-- end is known is written as a list.
buildValue :: Resolved -> [Expr Resolved] -> Expr Resolved
buildValue c args
  | u == TC.emptyUnique = List emptyAnno []
  | u == TC.consUnique, [x, List _ xs] <- args = List emptyAnno (x : xs)
  | u == TC.consUnique, [x, xs] <- args = Cons emptyAnno x xs
  | otherwise = App emptyAnno c args
 where
  u = getUnique c
