-- | What a rule's conditions say of each other: that @age > 18@ and
-- @age < 16@ are never both TRUE, that one of @age < 18@ and @age >= 18@
-- always is, that a colour which is red is not blue.
--
-- @l4 verify@ reads a condition as TRUE or FALSE and no further. An SMT solver
-- tells it here which answers cannot be given together, so that it finds a
-- contradiction between numbers, dates or choices as it finds one between
-- words.
--
-- The solver is asked of each condition, of each two that read the same input,
-- and whether all that do can be FALSE at once. Two are enough for limits on
-- one number, since limits of which each two leave room leave room together.
-- What takes three or more to see (@a < b@, @b < c@, @c < a@) is not found. A
-- question the solver does not answer yields no fact, and a finding less.
--
-- A BOOLEAN input is either, whatever the other inputs are, so nothing is asked
-- of one by itself, and a rule about nothing else needs no solver.
--
-- A condition that reads no input is not asked about. It is always TRUE or
-- always FALSE, as a rate that is set to 5 is never above 10, and whoever set
-- it knows.
module LSP.L4.Analysis.Facts
  ( factsBetween
  ) where

import Base
import Control.Applicative ((<|>))
import Data.Functor ((<&>))
import qualified Data.Set as Set
import qualified Data.Text as Text
import Optics (gplate, toListOf)

import L4.Analysis.Skeleton (Formula (..))
import L4.Prove.Lower
import L4.Prove.Smt
import L4.Syntax

import LSP.L4.Analysis.Solver (Solver (..), chunksOf)

-- | The facts between these conditions of a rule, each one a statement that
-- holds for every input.
factsBetween :: Solver -> ProveEnv -> Text -> [Input] -> [(Int, Expr Resolved)] -> IO [Formula Int]
factsBetween solver program rule inputs every
  | length conditions < 2 = pure []
  | otherwise = case together <|> together' of
      Just (known, space) | asked'@(_ : _) <- questions known ->
        fmap concat . for (chunksOf 256 (take mostQuestions asked')) $ \asked ->
          solver.solverRun seconds (script space asked) <&> \case
            Left _ -> []
            Right out -> [ never known q | (q, Just CsUnsat) <- zip asked (map readCheckSat (either (const []) id (parseSExprs out))) ]
      _ -> pure []
 where
  conditions = filter (not . null . inputsReadBy . snd) every
  lowered cs = either (const Nothing) (Just . (cs,)) (lowerAtoms program depth inputs rule (map snd cs))
  together = lowered conditions
  -- without those that cannot be put to a solver
  together' = lowered (filter (isJust . lowered . pure) conditions)

  script space asked = renderScript $
    [SList [Atom "set-option", Atom ":rlimit", Atom (Text.pack (show stepsEach))]]
      <> space.asSpace.obPreamble
      <> concat [ [SList [Atom "push", Atom "1"]] <> space.asHolds q <> [SList [Atom "pop", Atom "1"]] | q <- asked ]

  -- by position
  questions known =
    [ [(i, b)] | (i, (_, False)) <- numbered, b <- [True, False] ]
      <> [ [(i, a), (j, b)] | (i, x) : later <- tails numbered, (j, y) <- later, related x y, a <- [True, False], b <- [True, False] ]
      <> nubOrd [ [ (j, False) | j <- alike ] | (_, x) <- numbered, let alike = [ j | (j, y) <- numbered, related x y ], length alike > 2 ]
   where
    -- what each reads, and whether it is an input and no more
    numbered = zip [0 ..] [ (inputsReadBy e, isJust (path e)) | (_, e) <- known ]
    related (x, _) (y, _) = or [ isPrefixOf p q || isPrefixOf q p | p <- toList x, q <- toList y ]

  never known q = FOr [ (if b then FNot else id) (FVar (fst (known !! i))) | (i, b) <- q ]

  -- Each input an expression reads, with the fields it takes of it.
  inputsReadBy :: Expr Resolved -> Set [Unique]
  inputsReadBy e = case path e of
    Just p | isInput p -> Set.singleton p
    _ -> foldMap inputsReadBy (toListOf (gplate @(Expr Resolved)) e)
  path = \case
    Var _ r -> Just [getUnique r]
    App _ r [] -> Just [getUnique r]
    Proj _ e f -> (<> [getUnique f]) <$> path e
    _ -> Nothing
  isInput = maybe False (`Set.member` own) . listToMaybe
  own = Set.fromList [ getUnique r | i <- inputs, r <- i.inNames ]

-- | How far a recursion is followed.
depth :: Int
depth = 3

-- | For one run of the solver, and how many questions there are at most.
seconds, mostQuestions :: Int
seconds = 10
mostQuestions = 4096

-- | What one question may take, counted in the solver's steps and not in time,
-- so that a rule has the same findings on every computer. These are quick
-- questions or hopeless ones.
stepsEach :: Int
stepsEach = 50000
