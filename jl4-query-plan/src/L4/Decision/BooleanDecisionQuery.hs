{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE LambdaCase #-}

module L4.Decision.BooleanDecisionQuery (
  BoolExpr (..),
  DecisionQueryResult (..),
  QueryOutcome (..),
  VarImpact (..),
  CompiledDecisionQuery (..),
  compileDecisionQuery,
  queryDecision,

  -- * Many satisfiability checks over one BDD
  SatSession,
  newSatSession,
  NodeId,
  conjunctionIn,
  Branching (..),
  branchesOf,

  -- * The fewest questions
  RouteBudget (..),
  defaultRouteBudget,
  RouteResult (..),
  planRoute,
  planRouteWith,
) where

import qualified Data.IntMap.Strict as IntMap
import Data.IntMap.Strict (IntMap)
import qualified Data.IntSet as IntSet
import Data.List (sortOn)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Set (Set)
import qualified Data.Set as Set

data BoolExpr v
  = BTrue
  | BFalse
  | BVar !v
  | BNot !(BoolExpr v)
  | BAnd ![BoolExpr v]
  | BOr ![BoolExpr v]
  deriving stock (Eq, Ord, Show)

type NodeId = Int

data Node
  = Terminal !Bool
  | Branch !Int !NodeId !NodeId
  deriving stock (Eq, Show)

data Op = OpAnd | OpOr
  deriving stock (Eq, Ord, Show)

data Bdd = Bdd
  { nodes :: Map NodeId Node
  , uniqueTable :: Map (Int, NodeId, NodeId) NodeId
  , nextId :: !NodeId
  , applyMemo :: Map (Op, NodeId, NodeId) NodeId
  , negMemo :: Map NodeId NodeId
  }
  deriving stock (Eq, Show)

emptyBdd :: Bdd
emptyBdd =
  Bdd
    { nodes = Map.fromList [(0, Terminal False), (1, Terminal True)]
    , uniqueTable = Map.empty
    , nextId = 2
    , applyMemo = Map.empty
    , negMemo = Map.empty
    }

isTerminal :: NodeId -> Bool
isTerminal n = n == 0 || n == 1

mk :: Int -> NodeId -> NodeId -> Bdd -> (NodeId, Bdd)
mk v lo hi bdd
  | lo == hi = (lo, bdd)
  | otherwise =
      case Map.lookup (v, lo, hi) bdd.uniqueTable of
        Just existing -> (existing, bdd)
        Nothing ->
          let nid = bdd.nextId
              nodes' = Map.insert nid (Branch v lo hi) bdd.nodes
              uniq' = Map.insert (v, lo, hi) nid bdd.uniqueTable
           in (nid, bdd {nodes = nodes', uniqueTable = uniq', nextId = nid + 1})

var :: Int -> Bdd -> (NodeId, Bdd)
var v = mk v 0 1

neg :: NodeId -> Bdd -> (NodeId, Bdd)
neg nid bdd =
  case Map.lookup nid bdd.negMemo of
    Just cached -> (cached, bdd)
    Nothing ->
      case Map.lookup nid bdd.nodes of
        Nothing -> error "Internal error: BDD node not found"
        Just (Terminal False) ->
          let bdd' = bdd {negMemo = Map.insert nid 1 bdd.negMemo}
           in (1, bdd')
        Just (Terminal True) ->
          let bdd' = bdd {negMemo = Map.insert nid 0 bdd.negMemo}
           in (0, bdd')
        Just (Branch v lo hi) ->
          let (nlo, bdd1) = neg lo bdd
              (nhi, bdd2) = neg hi bdd1
              (res, bdd3) = mk v nlo nhi bdd2
              bdd4 = bdd3 {negMemo = Map.insert nid res bdd3.negMemo}
           in (res, bdd4)

opEval :: Op -> Bool -> Bool -> Bool
opEval OpAnd a b = a && b
opEval OpOr a b = a || b

apply :: Op -> NodeId -> NodeId -> Bdd -> (NodeId, Bdd)
apply op a b bdd
  | a == b = (a, bdd)
  | isTerminal a && isTerminal b =
      case (bdd.nodes Map.! a, bdd.nodes Map.! b) of
        (Terminal av, Terminal bv) ->
          if opEval op av bv then (1, bdd) else (0, bdd)
        _ -> error "Internal error: terminal node id did not map to Terminal"
  | otherwise =
      case Map.lookup (op, a, b) bdd.applyMemo of
        Just cached -> (cached, bdd)
        Nothing ->
          let an = bdd.nodes Map.! a
              bn = bdd.nodes Map.! b
              aVar = case an of
                Branch v _ _ -> v
                Terminal _ -> maxBound :: Int
              bVar = case bn of
                Branch v _ _ -> v
                Terminal _ -> maxBound :: Int
              top = min aVar bVar
              (aLo, aHi) = case an of
                Branch v lo hi | v == top -> (lo, hi)
                _ -> (a, a)
              (bLo, bHi) = case bn of
                Branch v lo hi | v == top -> (lo, hi)
                _ -> (b, b)
              (loRes, bdd1) = apply op aLo bLo bdd
              (hiRes, bdd2) = apply op aHi bHi bdd1
              (res, bdd3) = mk top loRes hiRes bdd2
              bdd4 = bdd3 {applyMemo = Map.insert (op, a, b) res bdd3.applyMemo}
           in (res, bdd4)

restrictVar :: Int -> Bool -> NodeId -> Bdd -> (NodeId, Bdd)
restrictVar v val = restrictMany (Map.singleton v val)

-- | The formula with these variables bound, in one pass: each node is
-- restricted once ('restricted'), and below the last variable bound nothing
-- changes, since a node's children are only ever on later variables.
restrictMany :: Map Int Bool -> NodeId -> Bdd -> (NodeId, Bdd)
restrictMany bindings nid0 bdd0 = case Map.lookupMax bindings of
  Nothing -> (nid0, bdd0)
  Just (lastVar, _) ->
    let go nid st@(bdd, restricted)
          | isTerminal nid = (nid, st)
          | Just r <- IntMap.lookup nid restricted = (r, st)
          | otherwise = case bdd.nodes Map.! nid of
              Terminal _ -> (nid, st)
              Branch v lo hi
                | v > lastVar -> (nid, st)
                | Just b <- Map.lookup v bindings ->
                    let (r, (bdd1, restricted1)) = go (if b then hi else lo) st
                     in (r, (bdd1, IntMap.insert nid r restricted1))
                | otherwise ->
                    let (nlo, st1) = go lo st
                        (nhi, (bdd2, restricted2)) = go hi st1
                        (r, bdd3) = mk v nlo nhi bdd2
                     in (r, (bdd3, IntMap.insert nid r restricted2))
        (root', (bdd', _)) = go nid0 (bdd0, IntMap.empty)
     in (root', bdd')

-- | The variables a formula depends on, each node visited once.
support :: NodeId -> Bdd -> Set Int
support root bdd = snd (go root (IntSet.empty, Set.empty))
 where
  go :: NodeId -> (IntSet.IntSet, Set Int) -> (IntSet.IntSet, Set Int)
  go nid acc@(seen, vars)
    | isTerminal nid = acc
    | nid `IntSet.member` seen = acc
    | otherwise =
        case bdd.nodes Map.! nid of
          Terminal _ -> acc
          Branch v lo hi -> go hi (go lo (IntSet.insert nid seen, Set.insert v vars))

determinedFromRoot :: NodeId -> Maybe Bool
determinedFromRoot 0 = Just False
determinedFromRoot 1 = Just True
determinedFromRoot _ = Nothing

data QueryOutcome v = QueryOutcome
  { determined :: Maybe Bool
  , support :: Set v
  }
  deriving stock (Eq, Show)

data VarImpact v = VarImpact
  { ifTrue :: QueryOutcome v
  , ifFalse :: QueryOutcome v
  }
  deriving stock (Eq, Show)

data DecisionQueryResult v = DecisionQueryResult
  { determined :: Maybe Bool
  , support :: Set v
  , ranked :: [v]
  , impact :: Map v (VarImpact v)
  }
  deriving stock (Eq, Show)

data CompiledDecisionQuery v = CompiledDecisionQuery
  { varOrder :: [v]
  , vToIdx :: Map v Int
  , idxToV :: Map Int v
  , root :: NodeId
  , bdd :: Bdd
  }

compileDecisionQuery :: (Ord v) => [v] -> BoolExpr v -> CompiledDecisionQuery v
compileDecisionQuery order expr =
  let vToIdx = Map.fromList (zip order [0 ..])
      (root, bdd0) = compile vToIdx expr emptyBdd
   in CompiledDecisionQuery
        { varOrder = order
        , vToIdx
        , idxToV = Map.fromList (zip [0 ..] order)
        , root
        , bdd = bdd0
        }

compile :: (Ord v) => Map v Int -> BoolExpr v -> Bdd -> (NodeId, Bdd)
compile vToIdx = \case
  BTrue -> \bdd -> (1, bdd)
  BFalse -> \bdd -> (0, bdd)
  BVar v ->
    case Map.lookup v vToIdx of
      Nothing -> error "Internal error: var not found in order"
      Just idx -> \bdd -> var idx bdd
  BNot e ->
    \bdd ->
      let (nid, bdd1) = compile vToIdx e bdd
       in neg nid bdd1
  BAnd es ->
    \bdd ->
      foldl
        (\(acc, bddAcc) e ->
          let (nid, bddE) = compile vToIdx e bddAcc
           in apply OpAnd acc nid bddE
        )
        (1, bdd)
        es
  BOr es ->
    \bdd ->
      foldl
        (\(acc, bddAcc) e ->
          let (nid, bddE) = compile vToIdx e bddAcc
           in apply OpOr acc nid bddE
        )
        (0, bdd)
        es

-- | Many satisfiability checks over one BDD. Each conjunct is compiled once,
-- memoised by its expression, and a conjunction is taken left to right, so
-- that checks whose conjuncts share a prefix share its work through the apply
-- memo. 'compileDecisionQuery' compiles its whole formula afresh, which for a
-- caller asking about every part of one large formula, each against the
-- rest, costs the whole formula every time.
data SatSession v = SatSession
  { ssVToIdx :: Map v Int
  , ssBdd :: Bdd
  , ssCompiled :: Map (BoolExpr v) NodeId
  }

-- | A session over these variables, in this order (the BDD's).
newSatSession :: (Ord v) => [v] -> SatSession v
newSatSession order = SatSession (Map.fromList (zip order [0 ..])) emptyBdd Map.empty

-- | The conjunction of these, unless it is unsatisfiable. In one session,
-- two conjunctions that say the same are one node.
conjunctionIn :: (Ord v) => [BoolExpr v] -> SatSession v -> (Maybe NodeId, SatSession v)
conjunctionIn = go 1
 where
  go 0 _ s = (Nothing, s)
  go acc [] s = (Just acc, s)
  go acc (c : cs) s =
    let (nid, s1) = compiledIn c s
        (acc', bdd') = if acc == 1 then (nid, s1.ssBdd) else apply OpAnd acc nid s1.ssBdd
     in go acc' cs s1 {ssBdd = bdd'}
  compiledIn c s = case Map.lookup c s.ssCompiled of
    Just nid -> (nid, s)
    Nothing ->
      let (nid, bdd') = compile s.ssVToIdx c s.ssBdd
       in (nid, s {ssBdd = bdd', ssCompiled = Map.insert c nid s.ssCompiled})

-- | A node of the BDD: what it comes to when its variable is FALSE or TRUE,
-- where 0 is FALSE and 1 is TRUE.
data Branching v = Branching
  { node :: !NodeId
  , on :: !v
  , whenFalse :: !NodeId
  , whenTrue :: !NodeId
  }

-- | Every node these depend on, themselves included, each after those it
-- branches to.
branchesOf :: SatSession v -> [NodeId] -> [Branching v]
branchesOf s roots = [Branching n (names IntMap.! v) lo hi | n <- IntSet.toAscList reached, Branch v lo hi <- [s.ssBdd.nodes Map.! n]]
 where
  names = IntMap.fromList [(i, v) | (v, i) <- Map.toList s.ssVToIdx]
  reached = foldl' visit IntSet.empty roots
  visit seen n
    | IntSet.member n seen = seen
    | Branch _ lo hi <- s.ssBdd.nodes Map.! n = visit (visit (IntSet.insert n seen) lo) hi
    | otherwise = seen

queryDecision :: (Ord v) => CompiledDecisionQuery v -> Map v Bool -> DecisionQueryResult v
queryDecision compiled bindings =
  let idxBindings =
        Map.fromList
          [ (idx, b)
          | (v, b) <- Map.toList bindings
          , Just idx <- [Map.lookup v compiled.vToIdx]
          ]
      (restrictedRoot, bdd1) = restrictMany idxBindings compiled.root compiled.bdd
      supportIdx = support restrictedRoot bdd1
      supportVs =
        Set.fromList
          [ v
          | idx <- Set.toList supportIdx
          , Just v <- [Map.lookup idx compiled.idxToV]
          ]
      outcomeOf rid bdd =
        QueryOutcome
          { determined = determinedFromRoot rid
          , support =
              Set.fromList
                [ v
                | idx <- Set.toList (support rid bdd)
                , Just v <- [Map.lookup idx compiled.idxToV]
                ]
          }
      impactMap =
        Map.fromList
          [ ( v
            , case Map.lookup v compiled.vToIdx of
                Nothing -> error "Internal error: var not found in order"
                Just idx ->
                  let (ridT, bddT) = restrictVar idx True restrictedRoot bdd1
                      (ridF, bddF) = restrictVar idx False restrictedRoot bdd1
                   in VarImpact
                        { ifTrue = outcomeOf ridT bddT
                        , ifFalse = outcomeOf ridF bddF
                        }
            )
          | v <- Set.toList supportVs
          ]
      determinableCount v =
        case Map.lookup v impactMap of
          Nothing -> 0 :: Int
          Just vi ->
            fromEnum (vi.ifTrue.determined /= Nothing)
              + fromEnum (vi.ifFalse.determined /= Nothing)
      level v = Map.findWithDefault 1000000 v compiled.vToIdx
      rankedVars =
        sortOn
          (\v -> (-determinableCount v, level v))
          (Set.toList supportVs)
   in DecisionQueryResult
        { determined = determinedFromRoot restrictedRoot
        , support = supportVs
        , ranked = rankedVars
        , impact = impactMap
        }


-- ---------------------------------------------------------------------------
-- The fewest questions
-- ---------------------------------------------------------------------------

-- | How far 'planRoute' searches before it gives up.
data RouteBudget = RouteBudget
  { maxSupport :: !Int
    -- ^ the most variables the formula may still depend on
  , maxStates :: !Int
    -- ^ the most distinct restricted formulas it may solve
  }
  deriving stock (Eq, Show)

-- | A search that solves more formulas than this rarely finishes: a table of
-- many CONSIDERs on the same inputs, which it cannot tell exclude each other.
-- It gives up in tens of milliseconds rather than most of a second, and the
-- route is then the ranked order.
defaultRouteBudget :: RouteBudget
defaultRouteBudget = RouteBudget {maxSupport = 40, maxStates = 2000}

data RouteResult
  = RouteDecided
    -- ^ the bindings already settle the formula
  | RouteOverBudget
  | RoutePlanned !Int !Int !Int
    -- ^ the index of the question to ask next; the questions, this one
    -- included, that settle the formula whatever the answers, when each next
    -- question is the one this plan picks; and the same for the answers that
    -- settle it soonest
  deriving stock (Eq, Show)

-- | The question to ask next so that the formula is settled after the fewest
-- questions in the worst case.
--
-- A question is a list of answers, each binding some variables; a single
-- variable is the question @[{v: True}, {v: False}]@, and a choice among
-- lanes binds all of its variables in each answer. A question is open while
-- the formula still depends on one of its variables. The cost of a formula is
-- 0 once it is settled, and otherwise the least, over its open questions, of
-- one more than the greatest cost of the formulas its answers leave. Ties go
-- to the question whose luckiest answer settles the formula soonest, and then
-- to the earlier question in the list. Answers that disagree with a known
-- binding are dropped.
--
-- Each restricted formula is solved once (a BDD node is canonical). Past the
-- budget the search stops and says so.
planRoute :: (Ord v) => RouteBudget -> CompiledDecisionQuery v -> Map v Bool -> [[Map v Bool]] -> RouteResult
planRoute = planRouteWith Set.empty

-- | 'planRoute', where a formula that depends on nothing but these variables
-- is settled too: they stand for outcomes that are neither TRUE nor FALSE
-- (evaluation stops), and no question asks them.
planRouteWith :: (Ord v) => Set v -> RouteBudget -> CompiledDecisionQuery v -> Map v Bool -> [[Map v Bool]] -> RouteResult
planRouteWith sinks budget compiled known questions
  | settled root bdd0 = RouteDecided
  | Set.size (support root bdd0 `Set.difference` sinkIdx) > budget.maxSupport = RouteOverBudget
  | otherwise = case solve root (RouteState bdd0 IntMap.empty 0) of
      Just (Solved w b q, _) | q >= 0 -> RoutePlanned q w b
      _ -> RouteOverBudget
 where
  toIdx m =
    Map.fromList
      [ (idx, b)
      | (v, b) <- Map.toList m
      , Just idx <- [Map.lookup v compiled.vToIdx]
      ]
  (root, bdd0) = restrictMany (toIdx known) compiled.root compiled.bdd

  sinkIdx = Map.keysSet (toIdx (Map.fromSet (const False) sinks))
  settled n bdd = isTerminal n || (not (Set.null sinkIdx) && support n bdd `Set.isSubsetOf` sinkIdx)

  agrees answer = and [Map.lookup v known `elem` [Nothing, Just b] | (v, b) <- Map.toList answer]

  qs :: [(Int, Set Int, [Map Int Bool])]
  qs =
    [ (qi, vars, answers)
    | (qi, answers0) <- zip [0 ..] questions
    , let answers = map toIdx (filter agrees answers0)
    , let vars = Set.unions (map Map.keysSet answers)
    , not (null answers)
    , not (Set.null vars)
    ]

  solve :: NodeId -> RouteState -> Maybe (Solved, RouteState)
  solve n st
    | settled n st.rsBdd = Just (Solved 0 0 (-1), st)
    | Just r <- IntMap.lookup n st.rsMemo = Just (r, st)
    | st.rsStates >= budget.maxStates = Nothing
    | otherwise =
        let sup = support n st.rsBdd
            open = [q | q@(_, vars, _) <- qs, not (Set.disjoint vars sup)]
         in case open of
              [] -> Nothing
              _ -> do
                (best, st1) <- foldlM (tryQuestion n) (Nothing, st) open
                r <- best
                pure (r, st1 {rsMemo = IntMap.insert n r st1.rsMemo, rsStates = st1.rsStates + 1})

  tryQuestion :: NodeId -> (Maybe Solved, RouteState) -> (Int, Set Int, [Map Int Bool]) -> Maybe (Maybe Solved, RouteState)
  tryQuestion n (best, st) (qi, _, answers) = do
    (costs, st') <- foldlM (tryAnswer n) ([], st) answers
    let candidate = Solved (1 + maximum (map fst costs)) (1 + minimum (map snd costs)) qi
    pure (Just (maybe candidate (better candidate) best), st')

  tryAnswer :: NodeId -> ([(Int, Int)], RouteState) -> Map Int Bool -> Maybe ([(Int, Int)], RouteState)
  tryAnswer n (acc, st) answer = do
    let (n', bdd') = restrictMany answer n st.rsBdd
    (Solved w b _, st') <- solve n' st {rsBdd = bdd'}
    pure ((w, b) : acc, st')

  better a b = if key a <= key b then a else b
  key (Solved w b q) = (w, b, q)

  foldlM f z xs = foldl' (\acc x -> acc >>= \a -> f a x) (Just z) xs

-- | The worst-case cost, the best-case cost, and the question that achieves
-- them (-1 for a settled formula).
data Solved = Solved !Int !Int !Int

data RouteState = RouteState
  { rsBdd :: !Bdd
  , rsMemo :: !(IntMap Solved)
  , rsStates :: !Int
  }
