-- | The game behind @l4 explore --by NAME@: which states a party can bring
-- about a goal from, on a graph the explorer has drawn. Pure and independent
-- of the explorer: it is given the edges, sorted into the party's, the
-- others' and the clock's, and says for each state what the party can make
-- sure of.
--
-- The rules are those of the Cure Rulings bench (C1 to C3) and ruling C on NL6:
--
-- * At each state the others may act first, any number of times (any path of
--   their act edges); then the party either acts or lets the single earliest
--   deadline pass; then the next state is reached and the others move again.
-- * A goal to REACH (a least fixpoint) is won from a state when every move of
--   the others stays in the winning set and the party has a move into it, and
--   from a whole circle of the others' moves when every way off it is won and
--   the party can still get to a win from every point on it. That is the circle
--   rule: the others cannot stop the party by going round for ever. A state
--   where the goal already holds ends the play, so it is no part of a circle:
--   the others' moves out of it are not counted, and a state they can reach
--   only through it is not one they can reach.
-- * A goal to STAY SAFE (a greatest fixpoint) is "never to be in a bad state",
--   and needs no end to the contract.
-- * The answers are 'Unilateral' (the party can make sure), 'NeedsCooperation'
--   (some course of events gets there, but the others may stand in the way) and
--   'OutOfReach' (none does), or 'Unknown'.
--
-- 'Unknown' is what a three-valued run says: the fixpoint is run with the open
-- states counted for the party and against it, and where the two differ the
-- answer is not settled. A state is open when the explorer cut it short, or
-- names something running there that it cannot draw. The same is done for a
-- cycle of the party's own acts, which does not show that time passes: run
-- without that credit and with it.
module L4.Lts.Explore.Cure
  ( Game (..)
  , Goal (..)
  , Class (..)
  , classify
  , combine
  , components
    -- * The single runs, for the tests
  , solveReach
  , solveSafe
  ) where

import Base
import qualified Base.Map as Map
import qualified Base.Set as Set
import Data.Graph (SCC (..), stronglyConnComp)

-- | The graph as the game sees it. States are numbers; every edge set leaves
-- out an edge from a state to itself, which is kept apart ('gmMineSelf',
-- 'gmTickSelf') because the others' self-loop counts for nothing and the
-- party's counts only where it shows that time passes.
data Game = MkGame
  { gmStates   :: ![Int]
  , gmMine     :: !(Map Int (Set Int))
    -- ^ the party's act edges
  , gmOthers   :: !(Map Int (Set Int))
    -- ^ every other party's act edges
  , gmTick     :: !(Map Int (Set Int))
    -- ^ the edge for the earliest deadline, which the party may let pass
  , gmMineSelf :: !(Set Int)
    -- ^ states where the party has an act that leads back to the same state
  , gmTickSelf :: !(Set Int)
    -- ^ states where the earliest deadline's tick leads back (time passes on a circle)
  , gmOpen     :: !(Set Int)
    -- ^ states the explorer cut short, or that name something it cannot draw
  }
  deriving stock (Eq, Show)

-- | What the party is after.
data Goal
  = Reach !(Set Int)
    -- ^ to bring about a state of this set
  | Safe !(Set Int)
    -- ^ never to be in a state of this set
  deriving stock (Eq, Show)

data Class
  = OutOfReach
  | NeedsCooperation
  | Unilateral
  | Unknown
  deriving stock (Eq, Ord, Show)

out :: Map Int (Set Int) -> Int -> Set Int
out m i = Map.findWithDefault Set.empty i m

-- | The strongly connected components of the graph that these successors give
-- over these states, a single state among them whether or not it loops.
components :: [Int] -> (Int -> Set Int) -> [Set Int]
components states succs =
  [ Set.fromList (case c of AcyclicSCC v -> [v]; CyclicSCC vs -> vs)
  | c <- stronglyConnComp [ (i, i, Set.toList (succs i)) | i <- states ] ]

-- | For each state, what the party can do about the goal, with the open states
-- counted both ways: a state is 'Unknown' where that changes the answer.
classify :: Game -> Goal -> Map Int Class
classify gm = \ case
  Reach g -> combine
    [ solveReach gm (g `Set.union` gm.gmOpen)  -- every open state counted a win
    , solveReach (cutOpen gm) g ]              -- and none, with no way out of it either
  Safe b -> combine
    [ solveSafe gm True (b `Set.difference` gm.gmOpen) gm.gmOpen   -- open states safe, own act cycles credited
    , solveSafe gm False (b `Set.union` gm.gmOpen) Set.empty ]     -- open states bad, they are not

-- | The game with the moves out of the open states taken away. A state the
-- explorer drew only in part may have a move that was not drawn, and the
-- others' can take the party's win away: in the run that counts the open
-- states as no win they are dead ends, whatever moves were drawn from them.
cutOpen :: Game -> Game
cutOpen gm = gm
  { gmMine = Map.withoutKeys gm.gmMine gm.gmOpen
  , gmOthers = Map.withoutKeys gm.gmOthers gm.gmOpen
  , gmTick = Map.withoutKeys gm.gmTick gm.gmOpen
  , gmMineSelf = gm.gmMineSelf `Set.difference` gm.gmOpen
  , gmTickSelf = gm.gmTickSelf `Set.difference` gm.gmOpen
  }

-- | The answers agree, or the state is not settled.
combine :: [Map Int Class] -> Map Int Class
combine = Map.unionsWith (\ a b -> if a == b then a else Unknown)

-- | A goal to reach. @goal@ is where it already holds.
solveReach :: Game -> Set Int -> Map Int Class
solveReach gm goal = Map.fromList [ (i, cls i) | i <- gm.gmStates ]
  where
    mine i = out gm.gmMine i
    oth i = out gm.gmOthers i
    tick i = out gm.gmTick i
    alone i = mine i `Set.union` tick i
    -- the goal ends the play: the others' moves out of a goal state are no part of a circle
    comps = components gm.gmStates (\ i -> if Set.member i goal then Set.empty else oth i)
    step w = Set.unions $ w :
      [ Set.singleton i
      | i <- gm.gmStates, not (Set.member i w)
      , oth i `Set.isSubsetOf` w, not (Set.null (alone i `Set.intersection` w)) ] <>
      [ c
      | c <- comps, not (c `Set.isSubsetOf` w)
      , all (\ i -> (oth i `Set.difference` c) `Set.isSubsetOf` w
                    && (Set.member i goal || not (Set.null (alone i `Set.intersection` w))))
            (Set.toList c) ]
    win = lfp goal
    lfp w = let w' = step w in if w' == w then w else lfp w'
    -- the states from which the goal can be reached by any moves at all
    preds = Map.fromListWith Set.union
      [ (j, Set.singleton i) | i <- gm.gmStates, j <- Set.toList (alone i `Set.union` oth i) ]
    reach seen [] = seen
    reach seen (x : xs) =
      let new = [ p | p <- Set.toList (out preds x), not (Set.member p seen) ]
      in reach (foldr Set.insert seen new) (new <> xs)
    can = reach goal (Set.toList goal)
    cls i
      | Set.member i win = Unilateral
      | Set.member i can = NeedsCooperation
      | otherwise = OutOfReach

-- | A goal never to be in a @bad@ state. @sinks@ are states counted safe
-- without looking at their moves (the open ones, in the run that counts them
-- for the party). @credit@: whether a cycle of the party's own acts, with no
-- tick on it, counts as a way of going on for ever.
solveSafe :: Game -> Bool -> Set Int -> Set Int -> Map Int Class
solveSafe gm credit bad sinks = Map.fromList [ (i, cls i) | i <- gm.gmStates ]
  where
    mine i = out gm.gmMine i
    oth i = out gm.gmOthers i
    tick i = out gm.gmTick i
    -- the party's act edges that lie on a cycle of its own acts
    onCycle = Map.fromList
      [ (i, n) | (n, c) <- zip [0 :: Int ..] (components gm.gmStates mine), i <- Set.toList c ]
    sameCycle i j = Map.lookup i onCycle == Map.lookup j onCycle
    mineKept i
      | credit = mine i
      | otherwise = Set.filter (\ j -> not (sameCycle i j)) (mine i)
    own i = Set.unions
      [ mineKept i, tick i
      , if Set.member i gm.gmTickSelf then Set.singleton i else Set.empty
      , if credit && Set.member i gm.gmMineSelf then Set.singleton i else Set.empty ]
    -- a state where the party has no move at all, as against moves it may not count
    hasMoves i = not (Set.null (mine i)) || not (Set.null (tick i))
                 || Set.member i gm.gmMineSelf || Set.member i gm.gmTickSelf
    good = Set.fromList gm.gmStates `Set.difference` bad
    gfp ok s = let s' = Set.filter (\ i -> Set.member i sinks || ok i s) s in if s' == s then s else gfp ok s'
    safe = gfp (\ i s -> oth i `Set.isSubsetOf` s && (not (hasMoves i) || not (Set.null (own i `Set.intersection` s)))) good
    some = gfp (\ i s -> not (hasMoves i) || not (Set.null ((own i `Set.union` oth i) `Set.intersection` s))) good
    cls i
      | Set.member i safe = Unilateral
      | Set.member i some = NeedsCooperation
      | otherwise = OutOfReach
