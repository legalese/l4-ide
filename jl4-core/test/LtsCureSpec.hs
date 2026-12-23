-- | The game behind @l4 explore --by NAME@ ("L4.Lts.Explore.Cure"): hand-built
-- graphs for the cases the Cure Rulings bench names, and a few hundred small
-- games, drawn the same way every run, against a solver that finds the same
-- sets by trying every subset of the states.
module LtsCureSpec (spec) where

import Data.List (subsequences)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Test.Hspec

import L4.Lts.Explore.Cure

-- | A game from its edges: the party's, the others', the clock's.
game :: Int -> [(Int, Int)] -> [(Int, Int)] -> [(Int, Int)] -> Game
game n mineEs othEs tickEs = MkGame
  { gmStates = [0 .. n - 1]
  , gmMine = edges [ e | e@(i, j) <- mineEs, i /= j ]
  , gmOthers = edges [ e | e@(i, j) <- othEs, i /= j ]
  , gmTick = edges [ e | e@(i, j) <- tickEs, i /= j ]
  , gmMineSelf = Set.fromList [ i | (i, j) <- mineEs, i == j ]
  , gmTickSelf = Set.fromList [ i | (i, j) <- tickEs, i == j ]
  , gmOpen = Set.empty
  }
  where edges es = Map.fromListWith Set.union [ (i, Set.singleton j) | (i, j) <- es ]

classOf :: Map.Map Int Class -> Int -> Class
classOf m i = Map.findWithDefault Unknown i m

reach :: [Int] -> Goal
reach = Reach . Set.fromList

safeFrom :: [Int] -> Goal
safeFrom = Safe . Set.fromList

spec :: Spec
spec = describe "L4.Lts.Explore.Cure" do
  describe "a goal to reach" do
    it "is the party's alone when it can act at every point of a circle the others go round for ever" do
      -- the porch light: the others switch it on and off for ever (0 and 1), and the party can repair (2) at either
      let cs = classify (game 3 [(0, 2), (1, 2)] [(0, 1), (1, 0)] []) (reach [2])
      map (classOf cs) [0, 1, 2] `shouldBe` [Unilateral, Unilateral, Unilateral]
    it "is not the party's alone when it can act at only one point of such a circle, but the others may let it" do
      let cs = classify (game 3 [(1, 2)] [(0, 1), (1, 0)] []) (reach [2])
      map (classOf cs) [0, 1, 2] `shouldBe` [NeedsCooperation, NeedsCooperation, Unilateral]
    it "needs the others where only they can bring it about" do
      let cs = classify (game 2 [] [(0, 1)] []) (reach [1])
      classOf cs 0 `shouldBe` NeedsCooperation
    it "is out of reach where no course of events gets there" do
      let cs = classify (game 3 [(0, 1)] [] []) (reach [2])
      classOf cs 0 `shouldBe` OutOfReach
    it "lets the clock be the party's move, one deadline at a time" do
      let cs = classify (game 2 [] [] [(0, 1)]) (reach [1])
      classOf cs 0 `shouldBe` Unilateral
    it "is the party's alone where the others' circle runs through the goal, which ends the play" do
      -- others 0<->1, 0->2, 2->0, 2->3; party 0->2, 1->2; goal {2}: nothing reaches 3 without passing through 2
      let cs = classify (game 4 [(0, 2), (1, 2)] [(0, 1), (1, 0), (0, 2), (2, 0), (2, 3)] []) (reach [2])
      map (classOf cs) [0, 1, 2, 3] `shouldBe` [Unilateral, Unilateral, Unilateral, OutOfReach]
    it "is the party's alone where the others reach a state only through the goal" do
      -- others 0<->1, 0->2, 2->3, 3->0; party 0->2, 1->2; goal {2}
      let cs = classify (game 4 [(0, 2), (1, 2)] [(0, 1), (1, 0), (0, 2), (2, 3), (3, 0)] []) (reach [2])
      map (classOf cs) [0, 1, 2] `shouldBe` [Unilateral, Unilateral, Unilateral]
    it "is not the party's alone where the others can take the goal away" do
      -- from 0 the party can reach the goal (2), but the others can move to a dead end (1) first
      let cs = classify (game 3 [(0, 2)] [(0, 1)] []) (reach [2])
      classOf cs 0 `shouldBe` NeedsCooperation
  describe "a goal never to be in a bad state" do
    it "is the party's alone when every way the others go stays safe" do
      let cs = classify (game 2 [(0, 1)] [] []) (safeFrom [])
      map (classOf cs) [0, 1] `shouldBe` [Unilateral, Unilateral]
    it "is lost where the others can force a bad state" do
      let cs = classify (game 3 [] [(0, 1), (0, 2)] []) (safeFrom [2])
      classOf cs 0 `shouldBe` NeedsCooperation
    it "is out of reach where every way leads to a bad state" do
      let cs = classify (game 2 [(0, 1)] [] []) (safeFrom [1])
      classOf cs 0 `shouldBe` OutOfReach
    it "is not settled where it depends on going round a cycle of the party's own acts for ever" do
      -- the rent: pay again and again, each time a new deadline, and nothing shows that time passes
      let cs = classify (game 1 [(0, 0)] [] []) (safeFrom [])
      classOf cs 0 `shouldBe` Unknown
    it "is settled where the cycle has a tick on it, which shows that time passes" do
      let cs = classify (game 1 [] [] [(0, 0)]) (safeFrom [])
      classOf cs 0 `shouldBe` Unilateral
    it "is not stopped by the others going round a circle of their own" do
      let cs = classify (game 2 [] [(0, 1), (1, 0)] []) (safeFrom [])
      map (classOf cs) [0, 1] `shouldBe` [Unilateral, Unilateral]
  describe "open states" do
    it "make a goal to reach not settled where it turns on them" do
      let g = (game 2 [(0, 1)] [] []) {gmOpen = Set.fromList [1]}
      classOf (classify g (reach [])) 0 `shouldBe` Unknown
    it "are not trusted for the moves drawn out of them: a move that was not drawn may be the others'" do
      -- 1 was drawn with one move, to the goal, but it is open: the others may have a move there that was not drawn
      let g = (game 3 [(0, 1), (1, 2)] [] []) {gmOpen = Set.fromList [1]}
      classOf (classify g (reach [2])) 0 `shouldBe` Unknown
      classOf (classify g (reach [2])) 1 `shouldBe` Unknown
    it "on the others' circle, with drawn moves, leave the answer not settled where the circle decides it" do
      -- others 0<->1, 0->2, 2->0, 2->3; party 0->2, 1->2 and 2->4; goal {4}; 2 is open
      let g = (game 5 [(0, 2), (1, 2), (2, 4)] [(0, 1), (1, 0), (0, 2), (2, 0), (2, 3)] []) {gmOpen = Set.fromList [2]}
      classOf (classify g (reach [4])) 0 `shouldBe` Unknown
    it "do not unsettle what does not turn on them" do
      let g = (game 3 [(0, 2)] [] []) {gmOpen = Set.fromList [1]}
      classOf (classify g (reach [2])) 0 `shouldBe` Unilateral
    it "make a goal to stay safe not settled where it turns on them, and settled where it does not" do
      -- the party's only move is into the open state, which counted for it is safe and against it is not
      let g = (game 2 [(0, 1)] [] []) {gmOpen = Set.fromList [1]}
      classOf (classify g (safeFrom [])) 0 `shouldBe` Unknown
      -- the party is in a bad state already, whatever the open one is
      classOf (classify g (safeFrom [0])) 0 `shouldBe` OutOfReach
  describe "against a solver that tries every subset of the states" do
    it "agrees on 1500 small games, for a goal to reach and for a goal to stay safe" do
      let games = [ randomGame seed | seed <- [1 .. 1500] ]
      [ (seed, g, goal) | (seed, g, goal) <- games, solveReach g goal /= naiveReach g goal ] `shouldBe` []
      [ (seed, credit, g, bad) | (seed, g, bad) <- games, credit <- [False, True]
                                , solveSafe g credit bad Set.empty /= naiveSafe g credit bad ] `shouldBe` []

-- | Deterministic pseudo-random numbers.
randoms :: Int -> [Int]
randoms seed = drop 1 (iterate (\ s -> (s * 1103515245 + 12345) `mod` 2147483648) (seed * 7919 + 17))

-- | A game of 2 to 6 states, from a seed: each possible edge is there with a
-- chance of its own, and the goal (or the bad states) is a third of the states.
randomGame :: Int -> (Int, Game, Set.Set Int)
randomGame seed = (seed, g, goal)
  where
    rs = randoms seed
    n = 2 + (case rs of r : _ -> r; [] -> 0) `mod` 5
    pairs = [ (i, j) | i <- [0 .. n - 1], j <- [0 .. n - 1] ]
    pick k xs period = [ p | (p, r) <- zip pairs (drop k xs), (r `div` 7) `mod` period == 0 ]
    mineEs = pick 1 rs 5
    othEs = pick (1 + n * n) rs 4
    tickEs = pick (1 + 2 * n * n) rs 6
    g = game n mineEs othEs tickEs
    goal = Set.fromList [ i | (i, r) <- zip [0 .. n - 1] (drop (1 + 3 * n * n) rs), (r `div` 7) `mod` 3 == 0 ]

subsetsOf :: [Int] -> [Set.Set Int]
subsetsOf = map Set.fromList . subsequences

-- | What 'solveReach' finds, from the rules and not from its method: the party
-- wins when the goal is reached, or when it moves only finitely often (the others
-- going round for ever counts for nothing). That is the nested fixpoint
-- mu X. nu Y. (goal or (every move of the others is in Y, and some move of the
-- party is in X)), with no components and no circle rule in it, so a misreading
-- of the circle rule in the solver does not show up here as agreement.
naiveReach :: Game -> Set.Set Int -> Map.Map Int Class
naiveReach gm goal = Map.fromList [ (i, cls i) | i <- gm.gmStates ]
  where
    all' = Set.fromList gm.gmStates
    mine i = Map.findWithDefault Set.empty i gm.gmMine
    oth i = Map.findWithDefault Set.empty i gm.gmOthers
    tick i = Map.findWithDefault Set.empty i gm.gmTick
    alone i = mine i `Set.union` tick i
    f x y = goal `Set.union` Set.fromList
      [ i | i <- gm.gmStates, oth i `Set.isSubsetOf` y, not (Set.null (alone i `Set.intersection` x)) ]
    nu x = let go y = let y' = f x y in if y' == y then y else go y' in go all'
    mu = let go x = let x' = nu x in if x' == x then x else go x' in go Set.empty
    win = mu
    moves i = alone i `Set.union` oth i
    can = grow goal
    grow t = let t' = Set.union t (Set.fromList [ i | i <- gm.gmStates, not (Set.null (moves i `Set.intersection` t)) ])
             in if t' == t then t else grow t'
    cls i
      | Set.member i win = Unilateral
      | Set.member i can = NeedsCooperation
      | otherwise = OutOfReach

-- | What 'solveSafe' finds, as the union of every set of good states that
-- keeps itself in.
naiveSafe :: Game -> Bool -> Set.Set Int -> Map.Map Int Class
naiveSafe gm credit bad = Map.fromList [ (i, cls i) | i <- gm.gmStates ]
  where
    mine i = Map.findWithDefault Set.empty i gm.gmMine
    oth i = Map.findWithDefault Set.empty i gm.gmOthers
    tick i = Map.findWithDefault Set.empty i gm.gmTick
    cyc i j = any (\ c -> Set.member i c && Set.member j c) (components gm.gmStates mine)
    mineKept i = if credit then mine i else Set.filter (not . cyc i) (mine i)
    own i = Set.unions
      [ mineKept i, tick i
      , if Set.member i gm.gmTickSelf then Set.singleton i else Set.empty
      , if credit && Set.member i gm.gmMineSelf then Set.singleton i else Set.empty ]
    hasMoves i = not (Set.null (mine i)) || not (Set.null (tick i)) || Set.member i gm.gmMineSelf || Set.member i gm.gmTickSelf
    good = [ i | i <- gm.gmStates, not (Set.member i bad) ]
    keepsSafe t = and [ oth i `Set.isSubsetOf` t && (not (hasMoves i) || not (Set.null (own i `Set.intersection` t))) | i <- Set.toList t ]
    keepsSome t = and [ not (hasMoves i) || not (Set.null ((own i `Set.union` oth i) `Set.intersection` t)) | i <- Set.toList t ]
    safe = Set.unions (filter keepsSafe (subsetsOf good))
    some = Set.unions (filter keepsSome (subsetsOf good))
    cls i
      | Set.member i safe = Unilateral
      | Set.member i some = NeedsCooperation
      | otherwise = OutOfReach
