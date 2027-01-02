-- | Which of a rule's conditions can hold together: that @age > 18@ and
-- @age < 16@ cannot, nor @a < b@, @b < c@ and @c < a@, nor a colour that is
-- both red and blue.
--
-- @l4 verify@ reads a condition as TRUE or FALSE and no further, and finds what
-- no input can do by how the conditions are joined. Each time it finds that
-- something can be, an SMT solver is asked here about the conditions
-- themselves, all of them at once. So a contradiction between numbers, dates
-- or choices is found as one between words is, however many conditions it
-- takes.
--
-- What the solver does not settle is taken to be possible, and counted. So is
-- what it cannot read, which may be TRUE or FALSE to it, and with it a
-- condition that reads no input: that one is always the same, as a rate that is
-- set to 5 is never above 10, and whoever set it knows.
module LSP.L4.Analysis.Together
  ( Reply (..)
  , askTogether
  , givesOf
  , neverAnswers
  ) where

import Base
import Control.Applicative ((<|>))
import Data.Functor ((<&>))
import qualified Data.IntSet as IntSet
import qualified Data.IntMap.Strict as IntMap
import qualified Data.Set as Set
import qualified Data.Text as Text
import Optics (gplate, toListOf)

import L4.Decision.BooleanDecisionQuery (Branching (..), NodeId)
import L4.Prove.Lower
import L4.Prove.Smt
import L4.Syntax

import LSP.L4.Analysis.Solver (Solver (..), chunksOf)

-- | Of the nodes asked about: those that no input makes TRUE, and how many the
-- solver did not settle.
data Reply = Reply
  { impossible :: [NodeId]
  , unsettled  :: Int
  }

instance Semigroup Reply where
  Reply a b <> Reply c d = Reply (a <> c) (b + d)

instance Monoid Reply where
  mempty = Reply [] 0

-- | How to ask about nodes of a rule's decision diagram, given its conditions
-- by the variables they have there. 'givesOf' such a variable is the one that is
-- TRUE where the condition gives a value. The solver is not told of it where a
-- rule that calls itself may never end, as it follows such a rule only so far: then
-- it is either. A node comes after those it branches to.
-- Without a condition that a solver can say more of than that it is TRUE or
-- FALSE, there is nothing to ask, and none is started. The effort is how many
-- times the usual the solver may take for each.
askTogether :: Solver -> Int -> ProveEnv -> Text -> [Input] -> [(Int, Expr Resolved)] -> [Branching Int] -> [NodeId] -> IO Reply
askTogether solver effort program rule inputs every = case together <|> together' of
  Just (known, space) | any (not . isInputItself . snd) known -> \branches nodes ->
    let reads' = readsOf known branches
        asked = filter (`IntSet.member` reads') nodes
     in fmap mconcat . for (chunksOf 256 asked) $ \chunk ->
          solver.solverRun (effort * seconds) (script known space branches chunk) <&> \case
            Left _ -> Reply [] (length chunk)
            Right out ->
              let said = map readCheckSat (either (const []) id (parseSExprs out)) <> repeat Nothing
               in Reply [ n | (n, Just CsUnsat) <- zip chunk said ] (length [ () | (_, r) <- zip chunk said, r `notElem` [Just CsSat, Just CsUnsat] ])
  _ -> \_ _ -> pure mempty
 where
  conditions = filter (readsInput . snd) every
  lowered cs = either (const Nothing) (Just . (cs,)) (lowerAtoms program depth inputs rule (map snd cs))
  together = lowered conditions
  -- without those that cannot be put to a solver
  together' = lowered (filter (isJust . lowered . pure) conditions)

  -- the nodes that depend on a condition the solver can say something of
  readsOf known = foldl' (\seen b -> if IntSet.member b.on telling || IntSet.member b.whenFalse seen || IntSet.member b.whenTrue seen then IntSet.insert b.node seen else seen) IntSet.empty
   where telling = IntSet.fromList (concat [ [v, givesOf v] | (v, e) <- known, not (isInputItself e) ])

  script known space branches chunk = renderScript $
    [SList [Atom "set-option", Atom ":rlimit", Atom (tshow (effort * stepsEach))]]
      <> space.asSpace.obPreamble
      <> [ SList [Atom "declare-const", open v, Atom "Bool"] | v <- nubOrd (map (.on) used), v `IntMap.notMember` points ]
      <> [ SList [Atom "define-fun", named b.node, SList [], Atom "Bool", SList [Atom "ite", condition b.on, named b.whenTrue, named b.whenFalse]] | b <- used ]
      <> concat [ [SList [Atom "push", Atom "1"], SList [Atom "assert", named n], SList [Atom "check-sat"], SList [Atom "pop", Atom "1"]] | n <- chunk ]
   where
    points = IntMap.fromList (concat
      [ (v, space.asPoint i) : [ (givesOf v, space.asGives i) | not (space.asSpace.obCautious || space.asSpace.obDeep) ]
      | (i, (v, _)) <- zip [0 ..] known ])
    condition v = IntMap.findWithDefault (open v) v points
    open v = Atom ("|l4.open." <> tshow v <> "|")
    named = \case
      0 -> Atom "false"
      1 -> Atom "true"
      n -> Atom ("|l4.node." <> tshow n <> "|")
    used = filter (\b -> IntSet.member b.node needed) branches
    needed = foldr (\b seen -> if IntSet.member b.node seen then IntSet.insert b.whenTrue (IntSet.insert b.whenFalse seen) else seen) (IntSet.fromList chunk) branches

  readsInput e = isInput e || any readsInput (toListOf (gplate @(Expr Resolved)) e)
  isInput = \case
    Var _ r -> getUnique r `Set.member` own
    App _ r [] -> getUnique r `Set.member` own
    _ -> False
  -- a BOOLEAN input is either, whatever the others are
  isInputItself = \case
    Proj _ e _ -> isInputItself e
    e -> isInput e
  own = Set.fromList [ getUnique r | i <- inputs, r <- i.inNames ]
  tshow :: Show a => a -> Text
  tshow = Text.pack . show

-- | The variable that is TRUE where the condition with this one gives a value, and
-- neither refuses nor stops with an error.
givesOf :: Int -> Int
givesOf v = negate v - 1

-- | Of these conditions, those that come to a REFUSE whatever the inputs are,
-- such as one that reads a rule that is still TBD. They are neither TRUE nor
-- FALSE, and nothing can be said of them together with others.
neverAnswers :: Solver -> Int -> ProveEnv -> Text -> [Input] -> [(Int, Expr Resolved)] -> IO [Int]
neverAnswers solver effort program rule inputs conditions = case lowerAtoms program depth inputs rule (map snd conditions) of
  Right space | space.asSpace.obRefuses, not space.asSpace.obCautious ->
    solver.solverRun (effort * seconds) (script space) <&> \case
      Left _ -> []
      Right out ->
        [ n | ((n, _), (Just CsUnsat, Just CsSat)) <- zip conditions (pairs (map readCheckSat (either (const []) id (parseSExprs out)))) ]
  _ -> pure []
 where
  -- it gives no value, and would if a REFUSE did
  script space = renderScript $
    [SList [Atom "set-option", Atom ":rlimit", Atom (Text.pack (show (effort * stepsEach)))]]
      <> space.asSpace.obPreamble
      <> concat
        [ [SList [Atom "push", Atom "1"], SList [Atom "assert", refused], SList [Atom "assert", space.asGives i], SList [Atom "check-sat"], SList [Atom "pop", Atom "1"]]
        | i <- [0 .. length conditions - 1], refused <- [SList [Atom "not", Atom answersSymbol], Atom answersSymbol] ]
  pairs = \case
    a : b : more -> (a, b) : pairs more
    _ -> []

-- | How far a recursion is followed.
depth :: Int
depth = 3

-- | For one run of the solver.
seconds :: Int
seconds = 10

-- | What one question may take, counted in the solver's steps and not in time,
-- so that a rule has the same findings on every computer. These are quick
-- questions or hopeless ones.
stepsEach :: Int
stepsEach = 500000
