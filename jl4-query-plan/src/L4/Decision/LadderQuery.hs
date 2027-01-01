-- | A ladder read as a boolean formula over its atoms, for the query plan.
--
-- Shared by every backend that plans from a ladder: the language server, the
-- web editor and jl4-service.
module L4.Decision.LadderQuery (
  ladderBoolExpr,
  ladderChoiceGroups,
  ladderStops,
  ladderAtomIds,
  ladderPhrases,
  plannedAtomIds,
  cachedDecisionQueryFromLadder,
  cachedDecisionQueryWithLadderAtomIds,
  cachedDecisionQueryForValue,
) where

import Data.IntMap.Strict (IntMap)
import qualified Data.IntMap.Strict as IntMap
import Data.IntSet (IntSet)
import qualified Data.IntSet as IntSet
import qualified Data.List as List
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe, mapMaybe, maybeToList)
import Data.Set (Set)
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as Text

import qualified L4.Decision.BooleanDecisionQuery as BDQ
import L4.Decision.QueryPlan (CachedDecisionQuery (..), ChoiceGroup (..), ChoiceLane (..), QueryStop (..))
import qualified L4.Decision.QueryPlan as QP
import qualified L4.Viz.Ladder as Ladder
import L4.Viz.VizExpr (ArmGuard (..), ConsiderArm (..), ID (..), IRExpr (..), InertContext (..), MemberPhrase, Name (..))

-- | The formula, the label of each of its variables, and the variables in the
-- order they are drawn.
--
-- A CONSIDER is a first-match chain. Each WHEN has a variable, its lane's
-- atom @g@; lane @i@ is taken when @g_i@ holds and no earlier @g@ does, and
-- the OTHERWISE when none does. When there is no OTHERWISE and the checker
-- found no case missing, the last WHEN is taken when no earlier one is, and
-- needs no variable of its own (its atom stays in the ladder). When cases are
-- missing, none of the WHENs holding fails, which is not TRUE. The CONSIDER
-- holds when the lane taken holds and so does its body. IF and BRANCH read
-- the same with their conditions in place of the @g@s.
ladderBoolExpr :: IRExpr -> (BDQ.BoolExpr Int, Map Int Text, [Int])
ladderBoolExpr expr =
  let (e, labels, order0) = go expr
   in (e, labels, List.nub order0)
 where
  go :: IRExpr -> (BDQ.BoolExpr Int, Map Int Text, [Int])
  go = \case
    TrueE _ _ -> (BDQ.BTrue, mempty, [])
    FalseE _ _ -> (BDQ.BFalse, mempty, [])
    UBoolVar _ nm _ _ _ _ _ -> var nm.unique nm.label
    App _ nm _args _ _ -> var nm.unique nm.label
    Not _ x ->
      let (ex, m, o) = go x
       in (BDQ.BNot ex, m, o)
    And _ xs ->
      let (es, ms, os) = unzip3 (map go xs)
       in (BDQ.BAnd es, mconcat ms, mconcat os)
    Or _ xs ->
      let (es, ms, os) = unzip3 (map go xs)
       in (BDQ.BOr es, mconcat ms, mconcat os)
    -- Inert elements evaluate to identity for their context: AND→True, OR→False
    InertE _ _ InertAnd -> (BDQ.BTrue, mempty, [])
    InertE _ _ InertOr -> (BDQ.BFalse, mempty, [])
    Consider _ _ arms missing -> chain (lanesOf arms missing)

  var u lbl = (BDQ.BVar u, Map.singleton u lbl, [u])

  -- Walk the lanes in order, with the tests of the lanes before.
  chain :: [Lane] -> (BDQ.BoolExpr Int, Map Int Text, [Int])
  chain = walk [] [] mempty []
   where
    walk _ acc labels order [] = (BDQ.BOr (reverse acc), labels, order)
    walk earlier acc labels order (l : rest) =
      let (test, tl, to) = case l.test of
            TestAtom u lbl -> var u lbl
            TestCondition c -> go c
            TestNone -> (BDQ.BTrue, mempty, [])
          (body, bl, bo) = go l.arm.body
          taken = BDQ.BAnd ([test | not (isNone l.test)] <> map BDQ.BNot earlier)
          earlier' = [test | not (isNone l.test)] <> earlier
       in walk earlier' (BDQ.BAnd [taken, body] : acc) (labels <> tl <> bl) (order <> to <> bo) rest

  isNone = \case
    TestNone -> True
    _ -> False

-- | What decides that a lane is taken, besides no earlier lane being taken.
data LaneTest
  = TestAtom Int Text
  -- ^ its atom, a variable
  | TestCondition IRExpr
  -- ^ an IF's condition
  | TestNone
  -- ^ nothing: the OTHERWISE or ELSE, or the last WHEN of a CONSIDER that
  -- covers every case

data Lane = Lane
  { index :: Int
  , arm :: ConsiderArm
  , test :: LaneTest
  }

-- | The lanes that can be taken, in order: those after an OTHERWISE never
-- are.
lanesOf :: [ConsiderArm] -> [Text] -> [Lane]
lanesOf arms missing = takeThrough (zipWith lane [0 ..] arms)
 where
  isOtherwise a = case a.guard of
    OtherwiseGuard _ -> True
    _ -> False
  patternIndices = [i | (i, a) <- zip [0 :: Int ..] arms, PatternGuard _ <- [a.guard]]
  covering = not (any isOtherwise arms) && null missing
  lastPattern = if null patternIndices then -1 else last patternIndices
  lane i a = Lane i a case a.guard of
    PatternGuard _
      | covering && i == lastPattern -> TestNone
      | Just n <- a.name -> TestAtom n.unique n.label
      | otherwise -> TestNone
    ConditionGuard c -> TestCondition c
    OtherwiseGuard _ -> TestNone
  takeThrough = \case
    [] -> []
    l : rest
      | isOtherwise l.arm -> [l]
      | otherwise -> l : takeThrough rest

-- | Each CONSIDER with WHEN arms, as one question whose answers are its
-- lanes. Choosing a lane binds the variable of every lane: its own true, the
-- others false. A lane with no variable (the OTHERWISE, or the last WHEN of
-- a CONSIDER that covers every case) binds them all false.
ladderChoiceGroups :: IRExpr -> [ChoiceGroup]
ladderChoiceGroups = \case
  TrueE {} -> []
  FalseE {} -> []
  UBoolVar {} -> []
  InertE {} -> []
  App _ _ args _ _ -> concatMap ladderChoiceGroups args
  Not _ x -> ladderChoiceGroups x
  And _ xs -> concatMap ladderChoiceGroups xs
  Or _ xs -> concatMap ladderChoiceGroups xs
  Consider cid scrutinee arms missing ->
    let lanes = lanesOf arms missing
        inner = concat [[c | ConditionGuard c <- [a.guard]] <> [a.body] | a <- arms]
        vars = [u | Lane {test = TestAtom u _} <- lanes]
        bindingFor own = Map.fromList [(u, Just u == own) | u <- vars]
        group =
          ChoiceGroup
            { choiceId = cid.id
            , label = scrutinee
            , lanes =
                [ ChoiceLane
                    { unique = n.unique
                    , atomId = fromMaybe (Text.pack (show n.unique)) l.arm.atomId
                    , label = case l.arm.guard of
                        PatternGuard p -> p
                        _ | null l.arm.covers -> "none of the above"
                          | otherwise -> Text.intercalate " or " l.arm.covers
                    , index = l.index
                    , binding = bindingFor case l.test of
                        TestAtom u _ -> Just u
                        _ -> Nothing
                    }
                | l <- lanes
                , Just n <- [l.arm.name]
                ]
            , binds = concatMap (.binds) arms
            , missing = missing
            }
        isPatternConsider = or [True | PatternGuard _ <- map (.guard) arms]
     in [group | isPatternConsider] <> concatMap ladderChoiceGroups inner

-- | Where evaluation can stop: each CONSIDER that leaves cases out, and
-- when evaluation reaches it with none of its WHENs holding, in the order
-- evaluation meets them. Evaluation reads an AND's operands left to right
-- and stops at the first FALSE (an OR's at the first TRUE), tries a
-- CONSIDER's WHENs in order, and reads the result of the first that holds
-- only; so a CONSIDER after a FALSE operand of an AND is never reached. A
-- call's arguments are not followed: the call is one atom.
ladderStops :: IRExpr -> [(QueryStop, BDQ.BoolExpr Int)]
ladderStops = go BDQ.BTrue
 where
  boolOf x = let (e, _, _) = ladderBoolExpr x in e
  go reach = \case
    Not _ x -> go reach x
    And _ xs -> concat [go (BDQ.BAnd (reach : map boolOf before)) x | (before, x) <- zip (List.inits xs) xs]
    Or _ xs -> concat [go (BDQ.BAnd (reach : map (BDQ.BNot . boolOf) before)) x | (before, x) <- zip (List.inits xs) xs]
    Consider cid scrutinee arms missing ->
      let lanes = lanesOf arms missing
          testOf l = case l.test of
            TestAtom u _ -> Just (BDQ.BVar u)
            TestCondition c -> Just (boolOf c)
            TestNone -> Nothing
          walk _ [] = []
          walk earlier (l : rest) =
            let notEarlier = map BDQ.BNot earlier
                inCondition = case l.test of
                  TestCondition c -> go (BDQ.BAnd (reach : notEarlier)) c
                  _ -> []
                taken = BDQ.BAnd (reach : maybeToList (testOf l) <> notEarlier)
             in inCondition <> go taken l.arm.body <> walk (maybeToList (testOf l) <> earlier) rest
          tests = mapMaybe testOf lanes
          -- every lane has a test, so none may hold
          canStop = not (null missing) && length tests == length lanes
       in walk [] lanes
            <> [ (QueryStop {choiceId = cid.id, label = scrutinee, missing}, BDQ.BAnd (reach : map BDQ.BNot tests))
               | canStop
               ]
    _ -> []

-- | The variable that stands for the result when evaluation stops at the
-- @k@th stop: atoms are numbered from zero up, so these are below zero.
stopVar :: Int -> Int
stopVar k = negate (k + 1)

-- | The formula with its stops: where a stop's condition holds and no
-- earlier one's does, the result is the stop's variable; where none holds,
-- the formula.
withStops :: BDQ.BoolExpr Int -> [(Int, BDQ.BoolExpr Int)] -> BDQ.BoolExpr Int
withStops f [] = f
withStops f stops =
  BDQ.BOr
    ( BDQ.BAnd (f : [BDQ.BNot c | (_, c) <- stops])
        : [ BDQ.BAnd (BDQ.BVar v : c : [BDQ.BNot c' | (_, c') <- earlier])
          | (earlier, (v, c)) <- zip (List.inits stops) stops
          ]
    )

-- | The query plan's cache of a ladder: its formula compiled, the atoms'
-- labels and inputs, its CONSIDERs, and where evaluation can stop.
cachedDecisionQueryFromLadder :: IRExpr -> IntMap IntSet -> IntMap (Set Ladder.InputRef) -> CachedDecisionQuery
cachedDecisionQueryFromLadder = cachedWithOrder id

-- | 'cachedDecisionQueryFromLadder', its variables in this order.
cachedWithOrder :: ([Int] -> [Int]) -> IRExpr -> IntMap IntSet -> IntMap (Set Ladder.InputRef) -> CachedDecisionQuery
cachedWithOrder reorder body deps inputRefs =
  let (boolExpr, labels, order) = ladderBoolExpr body
      stops = zip (map stopVar [0 ..]) (ladderStops body)
   in CachedDecisionQuery
        { varLabelByUnique = labels
        , varDepsByUnique = deps
        , varInputRefsByUnique = fmap (Set.map (\ref -> QP.MkInputRef ref.rootUnique ref.path)) inputRefs
        , compiled = BDQ.compileDecisionQuery (reorder order <> map fst stops) (withStops boolExpr [(v, c) | (v, (_, c)) <- stops])
        , choiceGroups = ladderChoiceGroups body
        , drawnAtomIds = mempty
        , stops = Map.fromList [(v, stop) | (v, (stop, _)) <- stops]
        , outcomes = Set.empty
        , givenOnly = Set.empty
        , implies = IntMap.empty
        }

-- | The query plan's cache of a rule that works out a value, drawn as whether
-- it is worked out ('Ladder.valueLadderByName'): its outcomes, which no
-- question asks and which come last in the BDD's order, under the choices
-- that lead to them; the atoms that say an input is given, answered yes
-- only; and for each other atom, those it answers when asked, for asking a
-- condition asks for what it reads (@asks@, each atom's inputs to the field).
cachedDecisionQueryForValue :: IRExpr -> IntMap IntSet -> IntMap (Set Ladder.InputRef) -> IntSet -> IntMap Ladder.InputRef -> IntMap (Set Ladder.InputRef) -> CachedDecisionQuery
cachedDecisionQueryForValue body deps inputRefs outcomes givens asks =
  (cachedWithOrder lastOutcomes body deps inputRefs)
    { outcomes = Set.fromList (IntSet.toList outcomes)
    , givenOnly = Set.fromList (IntMap.keys givens)
    , implies = IntMap.filter (not . null) (IntMap.mapWithKey answered asks)
    }
 where
  lastOutcomes order = filter (`IntSet.notMember` outcomes) order <> filter (`IntSet.member` outcomes) order
  -- an atom's input given whole gives every field of it
  answered u refs
    | IntMap.member u givens = []
    | otherwise =
        [ g
        | (g, r) <- IntMap.toList givens
        , any (\p -> p.rootUnique == r.rootUnique && p.path `List.isPrefixOf` r.path) (Set.toList refs)
        ]

-- | 'cachedDecisionQueryFromLadder', whose atoms keep the atomIds the ladder
-- gives them, for a client that draws the ladder in a call of its own and
-- answers its boxes by those ids.
cachedDecisionQueryWithLadderAtomIds :: IRExpr -> IntMap IntSet -> IntMap (Set Ladder.InputRef) -> CachedDecisionQuery
cachedDecisionQueryWithLadderAtomIds body deps inputRefs =
  (cachedDecisionQueryFromLadder body deps inputRefs) {drawnAtomIds = ladderAtomIds body}

-- | The atomId of each atom of the ladder, by its unique, as the language
-- server's decision graph names it ('LSP.L4.Viz.QueryPlan.annotateLadderWithAtomIds'):
-- a lane by the atomId it is drawn with, any other atom by the query plan's
-- own ('QP.atomIdByUnique'), which reads the atom's label and inputs, not its
-- unique, and so stays the same across edits of the file.
plannedAtomIds :: Text -> Map Int Text -> IRExpr -> IntMap IntSet -> IntMap (Set Ladder.InputRef) -> Map Int Text
plannedAtomIds fnName paramsByUnique body deps inputRefs =
  Map.union
    (Map.fromList [(l.unique, l.atomId) | g <- ladderChoiceGroups body, l <- g.lanes])
    (QP.atomIdByUnique fnName paramsByUnique (cachedDecisionQueryFromLadder body deps inputRefs))

-- | The atomId of each atom of the ladder, by its unique: leaves, calls and
-- lanes.
ladderAtomIds :: IRExpr -> Map Int Text
ladderAtomIds = \case
  TrueE {} -> mempty
  FalseE {} -> mempty
  InertE {} -> mempty
  UBoolVar _ nm _ _ aid _ _ -> Map.singleton nm.unique aid
  App _ nm args aid _ -> Map.insert nm.unique aid (foldMap ladderAtomIds args)
  Not _ x -> ladderAtomIds x
  And _ xs -> foldMap ladderAtomIds xs
  Or _ xs -> foldMap ladderAtomIds xs
  Consider _ _ arms _ ->
    mconcat
      [ Map.fromList [(n.unique, aid) | Just n <- [a.name], Just aid <- [a.atomId]]
          <> mconcat [ladderAtomIds c | ConditionGuard c <- [a.guard]]
          <> ladderAtomIds a.body
      | a <- arms
      ]

-- | What each box that is a call of the prelude's @elem@ says, by its unique
-- ('MemberPhrase'): the boxes the plan has an atom for, as 'ladderAtomIds'.
ladderPhrases :: IRExpr -> Map Int MemberPhrase
ladderPhrases = \case
  TrueE {} -> mempty
  FalseE {} -> mempty
  InertE {} -> mempty
  UBoolVar _ nm _ _ _ _ phrase -> maybe mempty (Map.singleton nm.unique) phrase
  App _ _ args _ _ -> foldMap ladderPhrases args
  Not _ x -> ladderPhrases x
  And _ xs -> foldMap ladderPhrases xs
  Or _ xs -> foldMap ladderPhrases xs
  Consider _ _ arms _ -> foldMap (\a -> mconcat [ladderPhrases c | ConditionGuard c <- [a.guard]] <> ladderPhrases a.body) arms
