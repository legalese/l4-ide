{-# LANGUAGE BangPatterns #-}
{-# LANGUAGE DeriveAnyClass #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedRecordDot #-}

module L4.Decision.BooleanDecisionQuery (
  BoolExpr (..),
  refusing,
  Verdict (..),
  DecisionQueryResult (..),
  QueryOutcome (..),
  VarImpact (..),
  CompiledDecisionQuery (..),
  compileDecisionQuery,
  compileDecisionQueryWithin,
  Limits (..),
  noLimits,
  planLimits,
  queryDecision,

  -- * Many satisfiability checks over one BDD
  SatSession,
  newSatSession,
  satisfiableIn,
  Held,
  heldTrue,
  holdIn,
  conjoinIn,
  possible,
  heldNode,
  NodeId,
  conjunctionIn,
  Branching (..),
  branchesOf,
) where

import Data.Aeson (FromJSON, ToJSON)
import qualified Data.IntMap.Strict as IntMap
import qualified Data.IntSet as IntSet
import Data.List (sortOn)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Ord (Down (..))
import Data.Set (Set)
import qualified Data.Set as Set
import GHC.Generics (Generic)

data BoolExpr v
  = BTrue
  | BFalse
  | BVar !v
  | BNot !(BoolExpr v)
  | BAnd ![BoolExpr v]
  | BOr ![BoolExpr v]
  | -- | @scope@ IMPLIES @requirement@ — the seam (DESIGN §25).
    --
    -- It compiles into the BDD classically, as @NOT scope OR requirement@, and that
    -- is not a compromise: to settle whether the rule HOLDS, that is exactly the
    -- proposition. What the classical form cannot do is say WHY it holds — a window
    -- the rule never reached and a window that complies both make it TRUE. So we keep
    -- the two sides as roots of their own (see 'CompiledDecisionQuery'), and read the
    -- verdict off them directly. Same value; different ink (§25.3).
    BImplies !(BoolExpr v) !(BoolExpr v)
  | -- | A leaf that refuses whenever evaluation reaches it (ruling R7: a refusal
    -- is a throw at force, never a value, and cannot be caught). It is not a
    -- question: no answer to it is ever used, since evaluation does not take one,
    -- so it is no variable of the diagram. An expression that holds one is planned
    -- by evaluation's own order ('compileLazy'), for which @x AND r@ is FALSE
    -- when @x@ is but @r AND x@ refuses.
    --
    -- No query planner builds a plan from one: each declines a rule that may
    -- refuse before it builds a plan ('L4.Refusal.planDecline'; QUESTIONS,
    -- option A, accepted by Meng 2026-12-26), and a leaf evaluation can only
    -- refuse at sits in a rule whose reasons hold its @REFUSE@. So this is
    -- unreachable from the service's query plan, the language server's
    -- @l4/queryPlan@, the web editor's planner and the REPL's @:queryplan@. It
    -- remains for this module's own tests and the "a refusal" example of
    -- @QueryPlanSpec@, which plan from a ladder of their own
    -- ('LSP.L4.Viz.QueryPlan.queryPlanFromLadder'), for @jl4/measure/M3Measure.hs@,
    -- and so that @l4 verify@, which matches it and never builds one, stays total.
    BRefuse !v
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
  , steps :: !Int
    -- ^ How many pairs of nodes 'apply' has worked out so far, each of which is
    -- an entry of 'applyMemo'.
  , limits :: !Limits
    -- ^ How much may be done ('compileDecisionQueryWithin'); no limit otherwise.
  , spent :: !Bool
    -- ^ A limit was reached. From then on every operation returns at once, and
    -- what the diagram says means nothing.
  }
  deriving stock (Eq, Show)

-- | How much building a decision diagram may take.
data Limits = Limits
  { maxNodes :: !Int
    -- ^ nodes made
  , maxSteps :: !Int
    -- ^ steps of joining two diagrams into one: pairs of their nodes worked out
  }
  deriving stock (Eq, Show)

noLimits :: Limits
noLimits = Limits {maxNodes = maxBound, maxSteps = maxBound}

-- | The limits of a query plan, in the service, the web editor and the REPL. A plan
-- reads the diagram over again for every condition, so the time of one grows with the
-- nodes and with the conditions.
--
-- Assumed, not ruled: settled from timings by Claude on 2027-01-02, pending Meng's
-- review.
planLimits :: Limits
planLimits = Limits {maxNodes = 100_000, maxSteps = 500_000}

emptyBdd :: Bdd
emptyBdd =
  Bdd
    { nodes = Map.fromList [(0, Terminal False), (1, Terminal True)]
    , uniqueTable = Map.empty
    , nextId = 2
    , applyMemo = Map.empty
    , negMemo = Map.empty
    , steps = 0
    , limits = noLimits
    , spent = False
    }

isTerminal :: NodeId -> Bool
isTerminal n = n == 0 || n == 1

mk :: Int -> NodeId -> NodeId -> Bdd -> (NodeId, Bdd)
mk v lo hi bdd
  | lo == hi = (lo, bdd)
  | otherwise =
      case Map.lookup (v, lo, hi) bdd.uniqueTable of
        Just existing -> (existing, bdd)
        Nothing | bdd.nextId >= bdd.limits.maxNodes -> (0, bdd {spent = True})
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
    Nothing | bdd.spent -> (0, bdd)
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
  | bdd.spent = (0, bdd)
  | a == b = (a, bdd)
  | isTerminal a && isTerminal b =
      case (bdd.nodes Map.! a, bdd.nodes Map.! b) of
        (Terminal av, Terminal bv) ->
          if opEval op av bv then (1, bdd) else (0, bdd)
        _ -> error "Internal error: terminal node id did not map to Terminal"
  | otherwise =
      case Map.lookup (op, a, b) bdd.applyMemo of
        Just cached -> (cached, bdd)
        Nothing | bdd.steps >= bdd.limits.maxSteps -> (0, bdd {spent = True})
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
              (loRes, bdd1) = apply op aLo bLo bdd {steps = bdd.steps + 1}
              (hiRes, bdd2) = apply op aHi bHi bdd1
              (res, bdd3) = mk top loRes hiRes bdd2
              bdd4 = bdd3 {applyMemo = Map.insert (op, a, b) res bdd3.applyMemo}
           in (res, bdd4)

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

-- | The roots the planner tracks: the function itself, and — when the body is a seam
-- — its two sides, compiled into the SAME diagram so they share variable indices and
-- hash-consing. Restricting all three under one set of bindings is what lets us report
-- a verdict instead of a bare truth value.
data Roots = Roots
  { fnRoot :: !NodeId
  , seamRoots :: !(Maybe (NodeId, NodeId))
  -- ^ @(scope, requirement)@, present iff the body IS a seam. Only a top-level seam
  -- has a verdict to report: it is the rule's own scope/requirement split. A seam
  -- buried inside an @AND@ is just a subterm, and the ladder's translator never emits
  -- one anyway — it peels exactly the outermost implication (DESIGN §25a).
  }
  deriving stock (Eq, Show)

-- | What a wizard may TELL a user — as opposed to what the function evaluates to.
--
-- The two are not the same thing, and that is the whole point. 'determined' is the
-- function's truth value and remains exactly that; for a seam it CANNOT be turned into
-- a verdict, because a vacuous case and a compliant one both make @NOT scope OR
-- requirement@ TRUE. Reporting that TRUE as "complies" is the N/A-vs-complies category
-- error the ladder fixes with two lamps (DESIGN §25.3) — and this type is those two
-- lamps, in the wizard.
data Verdict
  = -- | Not settled. There are still questions worth asking.
    Undetermined
  | -- | No seam: the function is TRUE.
    Holds
  | -- | No seam: the function is FALSE.
    Fails
  | -- | The rule reached this case, and the requirement is met.
    Complies
  | -- | The rule reached this case, and the requirement is not met.
    InBreach
  | -- | The rule never reached this case. Note the function is TRUE here, and saying
    -- so ("yes, you're fine") is not the same as saying you complied: you were never
    -- asked to. Vacuity is a STATE, not a way of passing.
    NotApplicable
  | -- | Evaluation reaches a refusal (R7): the model declines to answer this case,
    -- and no answer to anything left would change that. Not a truth value, so
    -- 'determined' is 'Nothing' with it. Not given by a query planner for a rule
    -- it plans, which declines a rule that may refuse first (see 'BRefuse').
    Refused
  deriving stock (Eq, Ord, Show, Read, Enum, Bounded, Generic)
  deriving anyclass (FromJSON, ToJSON)

-- | Read the verdict off the seam's two sides — the same two lamps 'lampsFor' lights
-- in @ladder-core@, and deliberately so: if the wizard and the picture disagreed about
-- a case, one of them would be lying to the same user.
verdictOf :: Roots -> Verdict
verdictOf rs = case rs.seamRoots of
  Nothing -> case determinedFromRoot rs.fnRoot of
    Just True -> Holds
    Just False -> Fails
    Nothing -> Undetermined
  Just (scopeRoot, reqRoot) -> case determinedFromRoot scopeRoot of
    Just False -> NotApplicable
    Just True -> case determinedFromRoot reqRoot of
      Just True -> Complies
      Just False -> InBreach
      Nothing -> Undetermined
    -- An UNKNOWN scope is undetermined even when the requirement is already met and
    -- the function is therefore settled TRUE. We would not know WHICH true it is, and
    -- "the rule does not reach you" and "you comply" go on different pieces of paper.
    Nothing -> Undetermined

-- | The atoms still worth asking about, as BDD indices.
--
-- This is where the seam changes the planner's behaviour, and it is the sharp edge of
-- the whole fix. The classical short-circuit — requirement TRUE, so the function is
-- TRUE, so stop — is valid only if you are computing a truth VALUE. If you are
-- computing a VERDICT it is wrong: a met requirement does not tell you whether the
-- rule bit, and the scope still does. So we take the support of the SIDES, not of the
-- function, and the interview continues until the verdict itself is settled.
--
-- It costs questions. That is the trade, made deliberately: a shorter interview that
-- ends in the wrong word is not a bargain.
supportIdxOf :: Bdd -> Roots -> Set Int
supportIdxOf bdd rs = case rs.seamRoots of
  Nothing -> support rs.fnRoot bdd
  Just (scopeRoot, reqRoot) ->
    support scopeRoot bdd
      <> if determinedFromRoot scopeRoot == Just False
        then -- N/A is settled. A requirement you will never be measured against is not
        -- worth a question, so the interview stops here rather than asking after a
        -- rule that has already been established not to reach you.
          Set.empty
        else support reqRoot bdd

-- | Uncertainty about the VERDICT, in bits.
--
-- With no seam this is just the binary entropy of the function, exactly as before. With
-- a seam, the requirement's uncertainty counts only to the extent the scope actually
-- bites — a requirement you will never be asked about carries no information about the
-- verdict — which is what puts scope questions ahead of requirement questions without
-- anyone having to hand-tune a heuristic to say so.
uncertainty :: Bdd -> Map Int Double -> Roots -> Double
uncertainty bdd weights rs = case rs.seamRoots of
  Nothing -> binaryEntropy (prob bdd weights rs.fnRoot)
  Just (scopeRoot, reqRoot) ->
    let pScope = prob bdd weights scopeRoot
     in binaryEntropy pScope + pScope * binaryEntropy (prob bdd weights reqRoot)

restrictRoots :: Map Int Bool -> Roots -> Bdd -> (Roots, Bdd)
restrictRoots bindings rs bdd =
  let (fnRoot', bdd1) = restrictMany bindings rs.fnRoot bdd
   in case rs.seamRoots of
        Nothing -> (Roots fnRoot' Nothing, bdd1)
        Just (scopeRoot, reqRoot) ->
          let (scopeRoot', bdd2) = restrictMany bindings scopeRoot bdd1
              (reqRoot', bdd3) = restrictMany bindings reqRoot bdd2
           in (Roots fnRoot' (Just (scopeRoot', reqRoot')), bdd3)

restrictRootsVar :: Int -> Bool -> Roots -> Bdd -> (Roots, Bdd)
restrictRootsVar v val = restrictRoots (Map.singleton v val)

-- | Binary entropy in bits; 0 at the deterministic ends. Mirror of
-- @binaryEntropy@ in @decision-query.ts@.
binaryEntropy :: Double -> Double
binaryEntropy p
  | p <= 0 || p >= 1 = 0
  | otherwise = negate p * logBase 2 p - (1 - p) * logBase 2 (1 - p)

-- | Probability that the function rooted at @root@ evaluates TRUE under an
-- independent model where BDD variable @v@ is true with weight @weights[v]@
-- (default 0.5). A model count in probability space; because it recurses only
-- on variables that actually appear, it is automatically correct for reduced
-- diagrams that skip variables. Memoized by node id. Mirror of @prob@ in
-- @robdd.ts@ (lines 171-186).
prob :: Bdd -> Map Int Double -> NodeId -> Double
prob bdd weights root = snd (go Map.empty root)
 where
  go :: Map NodeId Double -> NodeId -> (Map NodeId Double, Double)
  go memo nid
    | nid == 0 = (memo, 0)
    | nid == 1 = (memo, 1)
    | otherwise =
        case Map.lookup nid memo of
          Just cached -> (memo, cached)
          Nothing ->
            case bdd.nodes Map.! nid of
              Terminal b -> (memo, if b then 1 else 0)
              Branch v lo hi ->
                let (memo1, plo) = go memo lo
                    (memo2, phi) = go memo1 hi
                    w = Map.findWithDefault 0.5 v weights
                    res = (1 - w) * plo + w * phi
                 in (Map.insert nid res memo2, res)

data QueryOutcome v = QueryOutcome
  { determined :: Maybe Bool
  -- ^ The FUNCTION's truth value. Correct, and not a verdict — see 'Verdict'.
  , verdict :: Verdict
  -- ^ What may be said to a user. Switch on THIS, not on 'determined': for a seam,
  -- 'Complies' and 'NotApplicable' are both @determined = Just True@.
  , support :: Set v
  , refusedAt :: Set v
  -- ^ Where evaluation is sure to refuse, the refusing leaves ('BRefuse') it can
  -- reach first; otherwise empty.
  }
  deriving stock (Eq, Show)

data VarImpact v = VarImpact
  { ifTrue :: QueryOutcome v
  , ifFalse :: QueryOutcome v
  }
  deriving stock (Eq, Show)

data DecisionQueryResult v = DecisionQueryResult
  { determined :: Maybe Bool
  -- ^ The FUNCTION's truth value. Correct, and not a verdict — see 'Verdict'.
  , verdict :: Verdict
  -- ^ What may be said to a user.
  , support :: Set v
  , refusedAt :: Set v
  -- ^ Where evaluation is sure to refuse, the refusing leaves ('BRefuse') it can
  -- reach first; otherwise empty.
  , ranked :: [v]
  , impact :: Map v (VarImpact v)
  , scores :: Map v Double
    -- ^ Information gain (bits) about the outcome per support variable; higher =
    -- ask sooner. Mirror of @scores@ in @decision-query.ts@.
  }
  deriving stock (Eq, Show)

data CompiledDecisionQuery v = CompiledDecisionQuery
  { varOrder :: [v]
  , vToIdx :: Map v Int
  , idxToV :: Map Int v
  , roots :: Roots
  , bdd :: Bdd
  , lazyRoots :: Maybe (LazyRoots v)
  -- ^ Present iff the expression holds a refusing leaf ('BRefuse'). Then the plan
  -- is read off these, not off 'roots'; without one, 'roots' are what they always
  -- were, and so is every plan.
  , overBudget :: Bool
  -- ^ The diagram was past the limits of 'compileDecisionQueryWithin', so there is
  -- none here, and nothing may be read off this.
  }

compileDecisionQuery :: (Ord v) => [v] -> BoolExpr v -> CompiledDecisionQuery v
compileDecisionQuery = compileDecisionQueryWithin noLimits

-- | 'compileDecisionQuery', giving up once the diagram is past one of the limits
-- ('overBudget'). The size of a diagram depends on the order of the variables as well
-- as on their number. So there is a limit on its size and one on the steps of building
-- it.
--
-- Evaluating the result builds the diagram. What is kept is the diagram alone, or, past
-- a limit, only the fact that it was: whoever keeps the result and asks again is
-- answered at once.
--
-- The parts of an AND or an OR are joined from the last to the first ('lastFirst').
-- There is one diagram for a rule and an order of its variables, so this changes
-- nothing in it, but it changes how many nodes are made on the way. @order@ is mostly
-- the order in which the rule names them, and a part joined in front of the rest then
-- leaves the nodes of the rest as they are. Joined behind, it makes them all again: an
-- OR of 300 conditions made some 45,000 nodes for a diagram of 300.
compileDecisionQueryWithin :: (Ord v) => Limits -> [v] -> BoolExpr v -> CompiledDecisionQuery v
compileDecisionQueryWithin within order expr =
  let vToIdx = Map.fromList (zip order [0 ..])
      (fnRoot, bdd0) = compile vToIdx (lastFirst expr) emptyBdd {limits = within}
      -- Compile the seam's two sides as roots of their own. Recompiling them is
      -- near-free — the diagram is hash-consed, so every node comes straight back out
      -- of the unique table — and it buys us the one thing `fnRoot` threw away.
      (seamRoots, bdd1) = case expr of
        BImplies scope requirement ->
          let (scopeRoot, bddS) = compile vToIdx (lastFirst scope) bdd0
              (reqRoot, bddR) = compile vToIdx (lastFirst requirement) bddS
           in (Just (scopeRoot, reqRoot), bddR)
        _ -> (Nothing, bdd0)
      (lazyRoots, bdd2)
        | hasRefusal expr =
            let (fnLazy, bddL) = compileLazy vToIdx expr bdd1
                (seamLazy, bddS) = case expr of
                  BImplies scope requirement ->
                    let (s, b1) = compileLazy vToIdx scope bddL
                        (r, b2) = compileLazy vToIdx requirement b1
                     in (Just (s, r), b2)
                  _ -> (Nothing, bddL)
             in (Just (LazyRoots fnLazy seamLazy), bddS)
        | otherwise = (Nothing, bdd1)
      compiled =
        CompiledDecisionQuery
          { varOrder = order
          , vToIdx
          , idxToV = Map.fromList (zip [0 ..] order)
          , roots = Roots fnRoot seamRoots
          , bdd = emptyBdd
          , lazyRoots
          , overBudget = False
          }
   in if bdd2.spent
        then compiled {roots = Roots 0 Nothing, lazyRoots = Nothing, overBudget = True}
        else
          -- What a plan makes from here on is not held to the limits of the build,
          -- and does not read what the build remembered.
          let !kept = bdd2 {limits = noLimits, applyMemo = Map.empty, negMemo = Map.empty}
           in compiled {bdd = kept}
 where
  lastFirst :: BoolExpr v -> BoolExpr v
  lastFirst = \case
    BAnd es -> BAnd (reverse (map lastFirst es))
    BOr es -> BOr (reverse (map lastFirst es))
    BNot e -> BNot (lastFirst e)
    BImplies p q -> BImplies (lastFirst p) (lastFirst q)
    e -> e

-- | Compile an expression into the BDD.
compile :: (Ord v) => Map v Int -> BoolExpr v -> Bdd -> (NodeId, Bdd)
compile vToIdx = \case
  BTrue -> \bdd -> (1, bdd)
  BFalse -> \bdd -> (0, bdd)
  BVar v ->
    case Map.lookup v vToIdx of
      Nothing -> error "Internal error: var not found in order"
      Just idx -> \bdd -> var idx bdd
  -- Read as a variable here, so that 'roots' stay well-formed; with a refusing
  -- leaf in it, an expression is planned from 'lazyRoots' instead.
  BRefuse v ->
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
  -- Truth-functionally exact, and shape-destroying — which is why the sides are also
  -- kept whole, above. A nested seam gets only this, and rightly: it has no verdict.
  BImplies scope requirement ->
    \bdd ->
      let (scopeId, bdd1) = compile vToIdx scope bdd
          (negScopeId, bdd2) = neg scopeId bdd1
          (reqId, bdd3) = compile vToIdx requirement bdd2
       in apply OpOr negScopeId reqId bdd3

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
conjunctionIn = go heldTrue
 where
  go acc@(Held n) [] s = (if possible acc then Just n else Nothing, s)
  go acc (c : cs) s
    | not (possible acc) = (Nothing, s)
    | otherwise =
        let (h, s1) = holdIn c s
            (acc', s2) = conjoinIn acc h s1
         in go acc' cs s2

-- | Is the conjunction of these satisfiable?
satisfiableIn :: (Ord v) => [BoolExpr v] -> SatSession v -> (Bool, SatSession v)
satisfiableIn = go heldTrue
 where
  go acc [] s = (possible acc, s)
  go acc (c : cs) s
    | not (possible acc) = (False, s)
    | otherwise =
        let (h, s1) = holdIn c s
            (acc', s2) = conjoinIn acc h s1
         in go acc' cs s2

-- | A formula compiled into a session's diagram, for a caller that conjoins
-- the same formulas many times over: it compiles each once, and each
-- conjunction after that is one step over the two diagrams. It means nothing
-- in any other session.
newtype Held = Held NodeId

-- | The formula that asks nothing.
heldTrue :: Held
heldTrue = Held 1

-- | The node it is in the session's diagram: one node for one boolean function.
heldNode :: Held -> NodeId
heldNode (Held nid) = nid

-- | Is there an assignment under which it holds?
possible :: Held -> Bool
possible (Held nid) = nid /= 0

-- | Compile a formula into the session, once for each distinct formula.
holdIn :: (Ord v) => BoolExpr v -> SatSession v -> (Held, SatSession v)
holdIn c s = case Map.lookup c s.ssCompiled of
  Just nid -> (Held nid, s)
  Nothing ->
    let (nid, bdd') = compile s.ssVToIdx c s.ssBdd
     in (Held nid, s {ssBdd = bdd', ssCompiled = Map.insert c nid s.ssCompiled})

-- | The conjunction of two formulas the session holds.
conjoinIn :: Held -> Held -> SatSession v -> (Held, SatSession v)
conjoinIn (Held a) (Held b) s
  -- 'apply' would walk the whole of the other side to find it unchanged.
  | a == 1 = (Held b, s)
  | b == 1 = (Held a, s)
  | a == 0 || b == 0 = (Held 0, s)
  | otherwise =
      let (nid, bdd') = apply OpAnd a b s.ssBdd
       in (Held nid, s {ssBdd = bdd'})

-- | Make the leaves for these variables refusing leaves ('BRefuse').
refusing :: (Ord v) => Set v -> BoolExpr v -> BoolExpr v
refusing vs = go
 where
  go = \case
    BVar v | v `Set.member` vs -> BRefuse v
    BNot e -> BNot (go e)
    BAnd es -> BAnd (map go es)
    BOr es -> BOr (map go es)
    BImplies p q -> BImplies (go p) (go q)
    e -> e

hasRefusal :: BoolExpr v -> Bool
hasRefusal = \case
  BRefuse _ -> True
  BNot e -> hasRefusal e
  BAnd es -> any hasRefusal es
  BOr es -> any hasRefusal es
  BImplies p q -> hasRefusal p || hasRefusal q
  _ -> False

-- | What evaluating an expression comes to, as diagrams over the variables that
-- can be asked: when it is TRUE, when it is FALSE, and, for each refusing leaf,
-- when evaluation reaches that leaf first and so refuses with its reason. The
-- three cover every case and do not overlap, so where neither 'onTrue' nor
-- 'onFalse' holds, evaluation refuses.
data Lazy v = Lazy
  { onTrue :: !NodeId
  , onFalse :: !NodeId
  , refusesAt :: !(Map v NodeId)
  }
  deriving stock (Eq, Show)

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

-- | The lazy readings of the function and, for a seam, of its two sides
-- (see 'Roots').
data LazyRoots v = LazyRoots
  { fnLazy :: !(Lazy v)
  , seamLazy :: !(Maybe (Lazy v, Lazy v))
  }
  deriving stock (Eq, Show)

-- | Read an expression as evaluation reads it: left to right, stopping as soon
-- as the answer is known (@L4.EvaluateLazy.Machine.connectiveLeft@). So
-- @a AND b@ is FALSE wherever @a@ is, whatever @b@ would do, and refuses where
-- @a@ refuses, or @a@ is TRUE and @b@ refuses; @OR@ and @IMPLIES@ likewise. With
-- no refusing leaf this agrees with the classical diagram everywhere; with one,
-- it is what makes the plan and evaluation give the same answer in the order
-- the rule is written, which R7 records rather than removes.
compileLazy :: (Ord v) => Map v Int -> BoolExpr v -> Bdd -> (Lazy v, Bdd)
compileLazy vToIdx = \case
  BTrue -> \bdd -> (Lazy 1 0 Map.empty, bdd)
  BFalse -> \bdd -> (Lazy 0 1 Map.empty, bdd)
  BVar v ->
    case Map.lookup v vToIdx of
      Nothing -> error "Internal error: var not found in order"
      Just idx -> \bdd ->
        let (x, bdd1) = var idx bdd
            (nx, bdd2) = neg x bdd1
         in (Lazy x nx Map.empty, bdd2)
  BRefuse v -> \bdd -> (Lazy 0 0 (Map.singleton v 1), bdd)
  BNot e -> \bdd ->
    let (l, bdd1) = compileLazy vToIdx e bdd
     in (Lazy l.onFalse l.onTrue l.refusesAt, bdd1)
  BAnd es -> foldConnective lazyAnd (Lazy 1 0 Map.empty) es
  BOr es -> foldConnective lazyOr (Lazy 0 1 Map.empty) es
  BImplies p q -> \bdd ->
    let (lp, bdd1) = compileLazy vToIdx p bdd
        (lq, bdd2) = compileLazy vToIdx q bdd1
     in lazyImplies lp lq bdd2
 where
  -- Right to left, so that each operand is read after the ones before it.
  foldConnective op unit es bdd0 =
    case reverse es of
      [] -> (unit, bdd0)
      lastE : earlier ->
        let (acc0, bdd1) = compileLazy vToIdx lastE bdd0
         in foldl
              (\(acc, bddAcc) e ->
                let (l, bddE) = compileLazy vToIdx e bddAcc
                 in op l acc bddE
              )
              (acc0, bdd1)
              earlier

-- | @a AND b@: TRUE where both are; FALSE where @a@ is, or @a@ is TRUE and @b@
-- FALSE; refusing where @a@ refuses, or @a@ is TRUE and @b@ refuses.
lazyAnd :: (Ord v) => Lazy v -> Lazy v -> Bdd -> (Lazy v, Bdd)
lazyAnd a b bdd0 =
  let (t, bdd1) = apply OpAnd a.onTrue b.onTrue bdd0
      (tf, bdd2) = apply OpAnd a.onTrue b.onFalse bdd1
      (f, bdd3) = apply OpOr a.onFalse tf bdd2
      (r, bdd4) = thenRefuses a.onTrue a.refusesAt b.refusesAt bdd3
   in (Lazy t f r, bdd4)

-- | @a OR b@: TRUE where @a@ is, or @a@ is FALSE and @b@ TRUE; FALSE where both
-- are; refusing where @a@ refuses, or @a@ is FALSE and @b@ refuses.
lazyOr :: (Ord v) => Lazy v -> Lazy v -> Bdd -> (Lazy v, Bdd)
lazyOr a b bdd0 =
  let (ft, bdd1) = apply OpAnd a.onFalse b.onTrue bdd0
      (t, bdd2) = apply OpOr a.onTrue ft bdd1
      (f, bdd3) = apply OpAnd a.onFalse b.onFalse bdd2
      (r, bdd4) = thenRefuses a.onFalse a.refusesAt b.refusesAt bdd3
   in (Lazy t f r, bdd4)

-- | @p IMPLIES q@: TRUE where @p@ is FALSE, or both are TRUE; FALSE where @p@ is
-- TRUE and @q@ FALSE; refusing where @p@ refuses, or @p@ is TRUE and @q@ refuses.
lazyImplies :: (Ord v) => Lazy v -> Lazy v -> Bdd -> (Lazy v, Bdd)
lazyImplies p q bdd0 =
  let (tt, bdd1) = apply OpAnd p.onTrue q.onTrue bdd0
      (t, bdd2) = apply OpOr p.onFalse tt bdd1
      (f, bdd3) = apply OpAnd p.onTrue q.onFalse bdd2
      (r, bdd4) = thenRefuses p.onTrue p.refusesAt q.refusesAt bdd3
   in (Lazy t f r, bdd4)

-- | The refusals of a connective: the left operand's, and the right operand's
-- where the left one lets evaluation go on (@goOn@).
thenRefuses :: (Ord v) => NodeId -> Map v NodeId -> Map v NodeId -> Bdd -> (Map v NodeId, Bdd)
thenRefuses goOn left right bdd0 =
  Map.foldlWithKey'
    ( \(acc, bddAcc) v r ->
        let (reached, bdd1) = apply OpAnd goOn r bddAcc
         in case Map.lookup v acc of
              Nothing -> (Map.insert v reached acc, bdd1)
              Just already ->
                let (both, bdd2) = apply OpOr already reached bdd1
                 in (Map.insert v both acc, bdd2)
    )
    (left, bdd0)
    right

restrictLazy :: Map Int Bool -> Lazy v -> Bdd -> (Lazy v, Bdd)
restrictLazy bindings l bdd0 =
  let (t, bdd1) = restrictMany bindings l.onTrue bdd0
      (f, bdd2) = restrictMany bindings l.onFalse bdd1
      (bdd3, rs) =
        Map.mapAccum
          (\bddAcc r -> let (r', b) = restrictMany bindings r bddAcc in (b, r'))
          bdd2
          l.refusesAt
   in (Lazy t f rs, bdd3)

restrictLazyRoots :: Map Int Bool -> LazyRoots v -> Bdd -> (LazyRoots v, Bdd)
restrictLazyRoots bindings lr bdd0 =
  let (fn', bdd1) = restrictLazy bindings lr.fnLazy bdd0
   in case lr.seamLazy of
        Nothing -> (LazyRoots fn' Nothing, bdd1)
        Just (s, r) ->
          let (s', bdd2) = restrictLazy bindings s bdd1
              (r', bdd3) = restrictLazy bindings r bdd2
           in (LazyRoots fn' (Just (s', r')), bdd3)

lazyDetermined :: Lazy v -> Maybe Bool
lazyDetermined l
  | l.onTrue == 1 = Just True
  | l.onFalse == 1 = Just False
  | otherwise = Nothing

lazyRefused :: Lazy v -> Bool
lazyRefused l = l.onTrue == 0 && l.onFalse == 0

-- | 'verdictOf', read lazily: a refusal is a verdict of its own. The function
-- is asked first, since a seam can refuse whichever way a scope still open
-- comes out (@(x OR r) IMPLIES r@).
lazyVerdictOf :: LazyRoots v -> Verdict
lazyVerdictOf lr
  | lazyRefused lr.fnLazy = Refused
  | otherwise = case lr.seamLazy of
      Nothing -> case lazyDetermined lr.fnLazy of
        Just True -> Holds
        Just False -> Fails
        Nothing -> Undetermined
      Just (scope, requirement) -> case lazyDetermined scope of
        Just False -> NotApplicable
        Just True -> case lazyDetermined requirement of
          Just True -> Complies
          Just False -> InBreach
          Nothing -> Undetermined
        Nothing -> Undetermined

-- | The variables still worth asking about: those the outcome still turns on.
-- For a seam, the requirement's only while the scope can still be TRUE; none
-- once evaluation is sure to refuse.
lazySupportIdxOf :: Bdd -> LazyRoots v -> Set Int
lazySupportIdxOf bdd lr = case lr.seamLazy of
  _ | lazyRefused lr.fnLazy -> Set.empty
  Nothing -> sides lr.fnLazy
  Just (scope, requirement) ->
    sides scope
      <> if scope.onTrue == 0
        then Set.empty
        else sides requirement
 where
  sides l = support l.onTrue bdd <> support l.onFalse bdd

-- | The refusing leaves evaluation can still reach first.
lazyRefusedAt :: Lazy v -> Set v
lazyRefusedAt l = Map.keysSet (Map.filter (/= 0) l.refusesAt)

-- | 'uncertainty' over the three outcomes, TRUE, FALSE and a refusal. With no
-- chance of a refusal it is the binary entropy 'uncertainty' takes.
lazyUncertainty :: Bdd -> Map Int Double -> LazyRoots v -> Double
lazyUncertainty bdd weights lr = case lr.seamLazy of
  Nothing -> entropy3 lr.fnLazy
  Just (scope, requirement) ->
    entropy3 scope + prob bdd weights scope.onTrue * entropy3 requirement
 where
  entropy3 l =
    let pT = prob bdd weights l.onTrue
        pF = prob bdd weights l.onFalse
     in sum [negate p * logBase 2 p | p <- [pT, pF, 1 - pT - pF], p > 1e-12]

-- | Rank the still-unknown atoms by information gain about the outcome, given
-- the current bindings and per-atom priors @P(atom = TRUE)@ (default 0.5 when a
-- prior is absent). This subsumes the old "does answering it settle the
-- result?" heuristic — a variable that determines the outcome drives a branch to
-- a terminal so its entropy is 0, i.e. maximal gain — while also crediting a
-- variable that merely shrinks the remaining possibility space. Mirror of the
-- info-gain @rank@ in @decision-query.ts@ (lines 148-206). Ties break by variable
-- order for determinism.
queryDecision :: (Ord v) => CompiledDecisionQuery v -> Map v Double -> Map v Bool -> DecisionQueryResult v
queryDecision compiled priors bindings = case compiled.lazyRoots of
  Just lr -> queryDecisionLazy compiled lr priors bindings
  Nothing -> queryDecisionClassical compiled priors bindings

queryDecisionClassical :: (Ord v) => CompiledDecisionQuery v -> Map v Double -> Map v Bool -> DecisionQueryResult v
queryDecisionClassical compiled priors bindings =
  let idxBindings =
        Map.fromList
          [ (idx, b)
          | (v, b) <- Map.toList bindings
          , Just idx <- [Map.lookup v compiled.vToIdx]
          ]
      (restricted, bdd1) = restrictRoots idxBindings compiled.roots compiled.bdd
      -- Priors re-keyed to BDD indices, exactly as robdd.ts's weightByIndex.
      weightByIndex =
        Map.fromList
          [ (idx, w)
          | (v, w) <- Map.toList priors
          , Just idx <- [Map.lookup v compiled.vToIdx]
          ]
      -- Current uncertainty about the VERDICT, in bits.
      priorEntropy = uncertainty bdd1 weightByIndex restricted
      supportVs = varsOf (supportIdxOf bdd1 restricted)
      varsOf idxs =
        Set.fromList
          [ v
          | idx <- Set.toList idxs
          , Just v <- [Map.lookup idx compiled.idxToV]
          ]
      outcomeOf bdd rs =
        QueryOutcome
          { determined = determinedFromRoot rs.fnRoot
          , verdict = verdictOf rs
          , support = varsOf (supportIdxOf bdd rs)
          , refusedAt = Set.empty
          }
      -- Per support variable, compute both its impact and its info-gain score
      -- from the same restriction (mirrors the single loop in decision-query.ts).
      perVar v =
        case Map.lookup v compiled.vToIdx of
          Nothing -> error "Internal error: var not found in order"
          Just idx ->
            let (rsT, bddT) = restrictRootsVar idx True restricted bdd1
                (rsF, bddF) = restrictRootsVar idx False restricted bdd1
                impactV =
                  VarImpact
                    { ifTrue = outcomeOf bddT rsT
                    , ifFalse = outcomeOf bddF rsF
                    }
                w = Map.findWithDefault 0.5 idx weightByIndex
                -- Expected posterior entropy after asking this variable, weighted
                -- by how likely each answer is; info gain = prior - expected.
                expectedPosterior =
                  w * uncertainty bddT weightByIndex rsT
                    + (1 - w) * uncertainty bddF weightByIndex rsF
             in (impactV, priorEntropy - expectedPosterior)
      perVarMap = Map.fromList [(v, perVar v) | v <- Set.toList supportVs]
      impactMap = fmap fst perVarMap
      scoresMap = fmap snd perVarMap
      level v = Map.findWithDefault 1000000 v compiled.vToIdx
      rankedVars =
        sortOn
          (\v -> (Down (Map.findWithDefault 0 v scoresMap), level v))
          (Set.toList supportVs)
   in DecisionQueryResult
        { determined = determinedFromRoot restricted.fnRoot
        , verdict = verdictOf restricted
        , support = supportVs
        , refusedAt = Set.empty
        , ranked = rankedVars
        , impact = impactMap
        , scores = scoresMap
        }

-- | 'queryDecisionClassical', read lazily ('compileLazy'), for an expression
-- that holds a refusing leaf. The same shape, step for step; what differs is
-- what the diagrams say. A binding to a refusing leaf changes nothing, since
-- evaluation never takes one.
queryDecisionLazy :: (Ord v) => CompiledDecisionQuery v -> LazyRoots v -> Map v Double -> Map v Bool -> DecisionQueryResult v
queryDecisionLazy compiled lazyRoots priors bindings =
  let idxBindings =
        Map.fromList
          [ (idx, b)
          | (v, b) <- Map.toList bindings
          , Just idx <- [Map.lookup v compiled.vToIdx]
          ]
      (restricted, bdd1) = restrictLazyRoots idxBindings lazyRoots compiled.bdd
      weightByIndex =
        Map.fromList
          [ (idx, w)
          | (v, w) <- Map.toList priors
          , Just idx <- [Map.lookup v compiled.vToIdx]
          ]
      priorEntropy = lazyUncertainty bdd1 weightByIndex restricted
      supportVs = varsOf (lazySupportIdxOf bdd1 restricted)
      varsOf idxs =
        Set.fromList
          [ v
          | idx <- Set.toList idxs
          , Just v <- [Map.lookup idx compiled.idxToV]
          ]
      refusedAtOf lr
        | lazyRefused lr.fnLazy = lazyRefusedAt lr.fnLazy
        | otherwise = Set.empty
      outcomeOf bdd lr =
        QueryOutcome
          { determined = lazyDetermined lr.fnLazy
          , verdict = lazyVerdictOf lr
          , support = varsOf (lazySupportIdxOf bdd lr)
          , refusedAt = refusedAtOf lr
          }
      perVar v =
        case Map.lookup v compiled.vToIdx of
          Nothing -> error "Internal error: var not found in order"
          Just idx ->
            let (lrT, bddT) = restrictLazyRoots (Map.singleton idx True) restricted bdd1
                (lrF, bddF) = restrictLazyRoots (Map.singleton idx False) restricted bdd1
                impactV =
                  VarImpact
                    { ifTrue = outcomeOf bddT lrT
                    , ifFalse = outcomeOf bddF lrF
                    }
                w = Map.findWithDefault 0.5 idx weightByIndex
                expectedPosterior =
                  w * lazyUncertainty bddT weightByIndex lrT
                    + (1 - w) * lazyUncertainty bddF weightByIndex lrF
             in (impactV, priorEntropy - expectedPosterior)
      perVarMap = Map.fromList [(v, perVar v) | v <- Set.toList supportVs]
      impactMap = fmap fst perVarMap
      scoresMap = fmap snd perVarMap
      level v = Map.findWithDefault 1000000 v compiled.vToIdx
      rankedVars =
        sortOn
          (\v -> (Down (Map.findWithDefault 0 v scoresMap), level v))
          (Set.toList supportVs)
   in DecisionQueryResult
        { determined = lazyDetermined restricted.fnLazy
        , verdict = lazyVerdictOf restricted
        , support = supportVs
        , refusedAt = refusedAtOf restricted
        , ranked = rankedVars
        , impact = impactMap
        , scores = scoresMap
        }

