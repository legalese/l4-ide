-- | Which conditions give a value at every input, however long a list in it is.
--
-- A solver is told what a rule that calls itself gives down to a depth, and past
-- it nothing: neither what the rule gives nor whether it gives anything. For a
-- rule that can neither raise nor REFUSE, and that only walks along its input,
-- the second is known all the same: it gives a value. @elem@, @any@, @filter@
-- and @count@ of the prelude are such rules.
--
-- The check is a cautious one. It reads the expression and every rule it
-- reaches, and takes no account of when a part is evaluated: a division is one
-- that may be by zero, whatever is asked before it. It does not look at what is
-- compared: two functions cannot be, which every input shows.
module L4.Prove.Total
  ( Answers (..)
  , answersOf
  , textFunctions
  ) where

import Base
import Data.Graph (SCC (..), stronglyConnComp)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Optics (gplate, toListOf)

import L4.Desugar (carameliseNode)
import L4.Prove.Types
import L4.Syntax
import qualified L4.TypeCheck.Environment as TC

-- | The functions on text that give a value for every input, and of which sort.
-- REPLACE and SPLIT are not here: they fail when the text to look for is empty.
textFunctions :: [(Unique, Sort)]
textFunctions =
  [ (TC.stringLengthUnique, SReal), (TC.indexOfUnique, SReal)
  , (TC.containsUnique, SBool), (TC.startsWithUnique, SBool), (TC.endsWithUnique, SBool)
  , (TC.toUpperUnique, SText), (TC.toLowerUnique, SText), (TC.trimUnique, SText)
  , (TC.substringUnique, SText), (TC.charAtUnique, SText)
  ]

-- | Whether an expression gives a value.
data Answers
  = Perhaps
  | WhereItMatches
    -- ^ wherever the patterns it stands under as a whole match
    -- ('L4.Coverage.Rungs.inScope')
  | Always
  deriving stock (Eq, Ord)

-- | ... for all values of these inputs.
answersOf :: ProveEnv -> [Unique] -> Expr Resolved -> Answers
answersOf penv inputs e0
  | not (all answers nodes && all ends (stronglyConnComp calls)) = Perhaps
  | underPattern e0 = WhereItMatches
  | otherwise = Always
 where
  underPattern = \case
    LetIn _ _ e -> underPattern e
    Consider _ _ [MkBranch _ (When _ _) _] -> True
    _ -> False
  bodies = e0 : [ b | u <- Set.toList (reachedFrom penv e0), Just (MkDecide _ _ _ b) <- [Map.lookup u penv.peDecides] ]
  nodes = scoped e0 <> concatMap everyExpr (drop 1 bodies)
  scoped = \case
    e@(LetIn _ ds b) -> e : concatMap everyExpr (toListOf (gplate @(Expr Resolved)) ds) <> scoped b
    Consider _ scrut [MkBranch _ (When _ _) e] -> everyExpr scrut <> scoped e
    e -> everyExpr e

  -- every rule and local definition: its inputs, and what it is
  definitions = Map.fromList
    [ (getUnique r, (map getUnique ps, b))
    | MkDecide _ _ (MkAppForm _ r ps _) b <-
        Map.elems (Map.restrictKeys penv.peDecides (reachedFrom penv e0)) <> [ d | LocalDecide _ d <- concatMap locals nodes ] ]
  locals = \case
    Where _ _ ds -> ds
    LetIn _ ds _ -> ds
    _ -> []
  -- what is given: an input, or what a pattern or a function names
  given = Set.fromList (inputs <> concatMap fst (Map.elems definitions) <> [ u | b <- bodies, Def u _ <- toList b ])

  -- no node can raise or REFUSE, once its parts give a value
  answers e = case e of
    App _ r args | Just (ps, _) <- Map.lookup (getUnique r) definitions -> null args || length args == length ps
                 | isRule (getUnique r) -> False
    AppNamed _ r args _ -> maybe False (\(ps, _) -> length args == length ps) (Map.lookup (getUnique r) definitions)
    _ -> case carameliseNode e of
      App _ r args -> or
        [ Map.member (getUnique r) penv.peCtors
        , Set.member (getUnique r) given
        , Set.member (getUnique r) neverFail
        , length args == 1 && isField r ]
      DividedBy _ _ (Lit _ (NumericLit _ n)) -> n /= 0
      DividedBy {} -> False
      Proj _ _ r -> isField r
      Consider _ _ branches -> coversAll penv branches
      Where _ _ ds -> allDecided ds
      LetIn _ ds _ -> allDecided ds
      And {} -> True
      Or {} -> True
      Not {} -> True
      Implies {} -> True
      Equals {} -> True
      Plus {} -> True
      Minus {} -> True
      Times {} -> True
      Cons {} -> True
      Leq {} -> True
      Geq {} -> True
      Lt {} -> True
      Gt {} -> True
      Lam {} -> True
      IfThenElse {} -> True
      MultiWayIf {} -> True
      Lit {} -> True
      Percent {} -> True
      List {} -> True
      Concat {} -> True
      Inert {} -> True
      _ -> False
  allDecided ds = and [ case d of LocalDecide {} -> True; LocalAssume {} -> False | d <- ds ]
  isRule u = Map.member u penv.peDecides || Map.member u penv.peAssumes
  isField r = case Map.lookup (getUnique r) penv.peSels of
    Just (ty, _, _) -> length (constructorsOf penv ty) == 1
    Nothing -> Map.member (getUnique r) definitions
  neverFail = Set.fromList $ map fst textFunctions <>
    [ TC.trueUnique, TC.falseUnique, TC.floorUnique, TC.ceilingUnique, TC.roundUnique, TC.isIntegerUnique
    , TC.dateSerialUnique, TC.dateFromSerialUnique, TC.dateDayUnique, TC.dateMonthUnique, TC.dateYearUnique
    , TC.datetimeDateUnique, TC.datetimeTimeUnique, TC.datetimeSerialUnique
    , TC.timeHourUnique, TC.timeMinuteUnique, TC.timeSecondUnique, TC.timeToSerialUnique ]
    <> [ TC.nowSerialUnique ] <> [ u' | Zone _ <- [penv.peTimezone], u' <- [TC.todaySerialUnique, TC.currentTimeUnique] ]

  -- a definition that comes back to itself has to be nearer the end of one of
  -- its inputs each time
  calls = [ ((u, ps, b), u, map getUnique (toList b)) | (u, (ps, b)) <- Map.toList definitions ]
  ends = \case
    AcyclicSCC _ -> True
    CyclicSCC [(u, ps, b)] -> walksAlong u ps b
    CyclicSCC _ -> False

-- | Whether every call a definition makes to itself is given, as one and the
-- same input, a part of what that input is.
walksAlong :: Unique -> [Unique] -> Expr Resolved -> Bool
walksAlong self params body = length again == length (filter ((== self) . getUnique) (toList body)) && any shrinks (zip [0 ..] params)
 where
  again = [ args | App _ r args@(_ : _) <- everyExpr body, getUnique r == self ]
  shrinks (k, p) = all (\args -> case drop k args of App _ v [] : _ -> Set.member (getUnique v) (partsOf (Set.singleton p) Set.empty); _ -> False) again
  partsOf whole parts
    | Set.size more == Set.size parts = parts
    | otherwise = partsOf whole more
   where
    more = parts <> Set.fromList
      [ u
      | Consider _ (App _ v []) branches <- everyExpr body
      , Set.member (getUnique v) (whole <> parts)
      , MkBranch _ (When _ p) _ <- branches
      , inside <- case p of PatApp _ _ ps -> ps; PatCons _ a b -> [a, b]; _ -> []
      , Def u _ <- toList inside ]

-- | Whether some branch is taken, whatever is looked at.
coversAll :: ProveEnv -> [Branch Resolved] -> Bool
coversAll penv branches = any (\case MkBranch _ (Otherwise _) _ -> True; MkBranch _ (When _ p) _ -> matchesAll p) branches
  || case mapMaybe built patterns of
       (c, _) : _ | Just (ty, _) <- Map.lookup c penv.peCtors ->
         all (\c' -> or [ all matchesAll ps | Just (c'', ps) <- map built patterns, c'' == c' ]) (constructorsOf penv ty)
       _ -> False
 where
  patterns = [ p | MkBranch _ (When _ p) _ <- branches ]
  built = \case
    PatApp _ c ps -> Just (getUnique c, ps)
    PatCons _ a b -> Just (TC.consUnique, [a, b])
    _ -> Nothing
  matchesAll = \case
    PatVar {} -> True
    p | Just (c, ps) <- built p, Just (ty, _) <- Map.lookup c penv.peCtors -> length (constructorsOf penv ty) == 1 && all matchesAll ps
    _ -> False

constructorsOf :: ProveEnv -> Unique -> [Unique]
constructorsOf penv ty = case Map.lookup ty penv.peTypes of
  Just (Choices _ _ cs) -> map (getUnique . fst) cs
  _ -> []

-- | The rules an expression reads, through every rule it reaches.
reachedFrom :: ProveEnv -> Expr Resolved -> Set Unique
reachedFrom penv = go Set.empty . toList
 where
  go seen = \case
    [] -> seen
    r : more
      | Set.notMember u seen, Just (MkDecide _ _ _ b) <- Map.lookup u penv.peDecides -> go (Set.insert u seen) (toList b <> more)
      | otherwise -> go seen more
     where u = getUnique r

-- | An expression, and every expression in it.
everyExpr :: Expr Resolved -> [Expr Resolved]
everyExpr e = e : concatMap everyExpr (toListOf (gplate @(Expr Resolved)) e)
