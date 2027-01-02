-- | The boolean skeleton of a rule: its @AND@ \/ @OR@ \/ @NOT@ structure over
-- atoms, the conditions it does not break down further. @l4 verify@ checks the
-- skeleton for contradictions and dead limbs, and @l4 coverage@ takes its
-- atoms as the cover points of a decision.
--
-- It reads a rule as @unstable@'s ladder diagram reads it for those two
-- commands:
--
-- * @AND@, @OR@ and @NOT@ are structure, and a chain of one connective is one
--   node with many children;
-- * an @IMPLIES@ that is the whole rule is a seam, @scope IMPLIES requirement@,
--   kept as such; one inside the rule is read as @NOT scope OR requirement@;
-- * a first-match guarded chain (@IF@, @BRANCH@, a @CONSIDER@ whose patterns
--   can be tested for equality) is expanded into its rows ("L4.Viz.GuardedRows"):
--   row @i@ fires when its guard holds and no earlier one did;
-- * @TRUE@, @FALSE@ and inert prose are constants;
-- * anything else, a call to another rule among them, is an atom.
--
-- __Atom identity.__ Two atoms are one proposition when their terms are the
-- same: every annotation cleared and every name compared by what it refers to
-- ('identityOf', which says when that is enough). The ladder diagram's atomId
-- hashes the printed label, under which two different propositions can share an
-- id, so these commands key the term themselves and leave the diagram alone.
--
-- Treating two occurrences of one proposition as two atoms only makes a formula
-- more satisfiable, so a key that is too fine can hide a finding of
-- @l4 verify@ but cannot invent one. A key that is too coarse could, which is
-- why the key is the term and not its text.
module L4.Analysis.Skeleton
  ( -- * The skeleton
    Node (..)
  , Skel (..)
  , Part
  , Piece (..)
  , nodePart
  , writtenPart
  , lookFor
  , Atom (..)
  , AtomKey (..)
  , skeletonOf
  , scanAnd
  , scanOr
  , atomKey
  , nodeCount
  , normalFormWithin
  , atomsOf
    -- * Formulas
  , Formula (..)
  , formulaOf
  , formulaVars
  , mapFormula
    -- * Source positions
  , writtenStart
  ) where

import Base
import Control.Applicative ((<|>))
import Optics (gplate, toListOf)

import L4.Analysis.Identity (AtomKey (..), Reading, atomKey, identityOf)
import L4.Annotation
import L4.Desugar (carameliseExprByUnique)
import L4.Lexer (PosToken (..), TokenType (..), TSymbols (..), TKeywords (..))
import L4.Parser.SrcSpan (SrcPos, SrcRange (..))
import L4.Print (prettyLayout)
import L4.Syntax
import qualified L4.Transform as Transform
import qualified L4.TypeCheck as TC
import qualified L4.Viz.GuardedRows as GR

----------------------------------------------------------------------------
-- The skeleton
----------------------------------------------------------------------------

-- | A node of the skeleton, with where its text starts in the source when it
-- was drawn from source ('writtenStart'). A node the reading makes up (the
-- negation of an earlier guard that a row of a guarded chain carries, a
-- connective 'Transform.simplify' builds) has no start.
data Node = Node
  { start  :: !(Maybe SrcPos)
  , origin :: !(Maybe SrcPos)
    -- ^ for a copy of a guard, which nobody wrote there, the start of the guard
  , part   :: !(Maybe Piece)
    -- ^ the piece of the source it is, or is a copy of
  , look   :: !(Maybe SrcPos)
    -- ^ where a reader finds it: 'start'; for a row, where the row starts; for
    -- the guard of a row, in that row, where the guard is written; for the
    -- negation of an earlier guard, nowhere
  , row    :: !(Maybe Bool)
    -- ^ for a row, whether its last part is its answer, and the others are what an
    -- input has to meet to get there. Where its answer is TRUE there is no such
    -- part, and all of it is what an input has to meet.
  , skel   :: !Skel
  }

-- | A piece of the source, by which an expression and the copies of it that
-- putting the local definitions in place makes are known: where its text
-- starts, and its extent, which tells it from its own first part. The NOT that
-- an @UNLESS@ stands for has no text of its own, so it is told from what is
-- under it by how many such it is.
type Part = (SrcPos, SrcRange, Int)

-- | An expression, or the answer of one row of a chain, by the chain and the row
-- ('GR.mapAnswer'): without its answer a row adds nothing. The answer's own text
-- does not do, since a definition that is named there can be named elsewhere.
data Piece = Whole !Part | AnswerOf !Part !Int
  deriving stock (Eq, Ord, Show)

-- | The piece of the source a node stands for, and whether it is TRUE where that
-- is, or FALSE: a NOT that the reading made stands for what is under it.
nodePart :: Node -> Maybe (Piece, Bool)
nodePart n = case (n.part, n.skel) of
  (Just p, _) -> Just (p, True)
  (_, SNot x) -> second not <$> nodePart x
  _ -> Nothing

-- | The piece of the source an expression is.
writtenPart :: Expr Resolved -> Maybe Part
writtenPart e = do
  p <- writtenStart e
  r <- rangeOf e
  pure (p, r, case writtenPart =<< negated of
    Just (p', r', n) | (p', r') == (p, r) -> n + 1
    _ -> 0)
 where
  negated = case e of
    Not _ x -> Just x
    App _ n [x] | getUnique n == TC.notUnique -> Just x
    _ -> Nothing

-- | Where to look for what a node says: where it is written, or where the first of
-- its conditions that is written there is, which may be written elsewhere in the
-- rule too.
lookFor :: Node -> Maybe SrcPos
lookFor n = n.look <|> listToMaybe (looks isAtom <> looks (const True)) <|> listToMaybe (mapMaybe (.origin) leaves)
 where
  looks p = mapMaybe (.look) (filter p leaves)
  isAtom l = case l.skel of
    SAtom {} -> True
    _ -> False
  leaves = go n
  go m = case m.skel of
    SAnd xs -> concatMap go xs
    SOr xs -> concatMap go xs
    SNot x -> go x
    SImplies a b -> go a <> go b
    SConst _ -> [m]
    SAtom _ _ -> [m]

data Skel
  = SAnd [Node]
  | SOr [Node]
  | SNot Node
  | SImplies Node Node
    -- ^ the seam: the scope and the requirement of a rule that is an @IMPLIES@
  | SConst Bool
  | SAtom !Int Atom
    -- ^ an occurrence, numbered in the order it was met, and its atom

-- | A condition the skeleton does not break down.
data Atom = Atom
  { key   :: !AtomKey
  , expr  :: !(Expr Resolved)
  , label :: !Text
  }

-- | The skeleton of a BOOLEAN expression, and with 'True' each side of the seam
-- in conjunctive normal form first ('Transform.simplify'), as @l4 verify@'s main
-- pass reads it. Locals are expected to have been put in already
-- ('Transform.inlineLocalBindingsForDrawing'), and the names in what came of it
-- to have been told apart ('tellNamesApart'); a @WHERE@ that is left is looked
-- through, and a reference to one of its bindings is an atom.
--
-- The type checker turns each operator into a call to a builtin function
-- (@AND@ into @__AND__@), so the expression is caramelised first, as the ladder
-- diagram does ('carameliseExprByUnique'): its operators are operators again, and
-- a rule's own definition of one is still a call to that definition.
skeletonOf :: Bool -> Expr Resolved -> State Reading Node
skeletonOf normalForm = top . carameliseExprByUnique
 where
  top :: Expr Resolved -> State Reading Node
  top = \case
    Where _ e _ -> top e
    Implies _ p q -> plain <$> (SImplies <$> side p <*> side q)
    e -> side e

  side e = go (if normalForm then Transform.simplify e else e)

  -- A node keeps the start of the first expression it was drawn from: through
  -- a WHERE the inner expression's, which is narrower.
  go :: Expr Resolved -> State Reading Node
  go e = do
    n <- draw e
    pure case n.start of
      Just _ -> n
      Nothing -> n { start = writtenStart e, part = (Whole <$> writtenPart e) <|> n.part, look = writtenStart e <|> n.look, row = n.row <* guard (isNothing (writtenStart e)) }

  draw :: Expr Resolved -> State Reading Node
  draw e = case e of
    Not _ x -> plain . SNot <$> go x
    Implies _ p q -> do
      p' <- go p
      q' <- go q
      pure (plain (SOr [negateNode p', q']))
    And {} -> plain . SAnd <$> traverse go (scanAnd e)
    Or {} -> plain . SOr <$> traverse go (scanOr e)
    Where _ e' _ -> go e'
    Inert _ _ ctx -> pure (plain (SConst (ctx /= InertCtxOr)))
    App _ r []
      | getUnique r == TC.trueUnique -> pure (plain (SConst True))
      | getUnique r == TC.falseUnique -> pure (plain (SConst False))
    _ | Just rows <- GR.normaliseGuarded e
      , not (any (GR.hasEffectfulNode . fst) rows.grRows) ->
          guarded e rows
      | otherwise -> atom e

  atom e = do
    (n, k) <- identityOf e
    pure (plain (SAtom n (Atom k e (prettyLayout e))))

  -- Row i fires when its guard holds and no earlier guard did; the OTHERWISE,
  -- when no guard does. Each guard is read once, and every later occurrence
  -- is a copy of that reading with no place in the source, so that its atoms
  -- are the same atoms ('copyOf'). Only the row that the guard is the guard of
  -- is where a reader looks for it.
  guarded e rows = do
    canonical <- traverse (go . fst) rows.grRows
    let (starts, restStarts) = GR.rowStarts (writtenStart e) e
        -- A row that nobody wrote, as one of a rule written as clauses, is where
        -- its answer is. Where that is the rows of the next input, nobody wrote it
        -- either: it is its one row, if it has only one.
        asRow i b answer before after' =
          let n = placed i b answer (conj (before <> after'))
           in if null before then n else n { row = Just (not (null after')) }
        placed i b answer n = case join (listToMaybe (drop i (starts <> [restStarts]))) of
          Just p -> n { part = (`AnswerOf` i) <$> writtenPart e, look = Just p }
          Nothing -> n { part = (Whole <$> writtenPart b) <|> answer, look = n.look <|> writtenStart b }
        guardAt i = copyOf (canonical !! i)
        negatedAt j = negateNode (unseen (guardAt j))
        prefixFor i
          | rows.grDisjoint = []
          | otherwise = map negatedAt [0 .. i - 1]
        allNegated = map negatedAt [0 .. length canonical - 1]
        rowAt i (_, b) = case GR.literalBool b of
          Just False -> pure Nothing
          Just True -> pure (Just (asRow i b Nothing (prefixFor i <> [guardAt i]) []))
          Nothing -> do
            b' <- go b
            pure (Just (asRow i b b'.part (prefixFor i <> [guardAt i]) [b']))
        fallback = case rows.grOtherwise of
          Nothing -> pure Nothing
          Just b0 -> case GR.literalBool b0 of
            Just False -> pure Nothing
            Just True -> pure (Just (if null allNegated then plain (SConst True) else asRow (length canonical) b0 Nothing allNegated []))
            Nothing -> do
              b' <- go b0
              pure (Just (asRow (length canonical) b0 b'.part allNegated [b']))
    rs <- sequence (zipWith rowAt [0 ..] rows.grRows)
    fb <- fallback
    pure case catMaybes (rs <> [fb]) of
      [] -> plain (SConst False)
      [d] -> d
      ds -> plain (SOr ds)

  conj = \case
    [] -> plain (SConst True)
    [x] -> x
    xs -> plain (SAnd xs)

  copyOf = everyNode \n -> n { start = Nothing, origin = n.start <|> n.origin }
  unseen = everyNode \n -> n { look = Nothing }

-- | Change every node, and nothing of its structure.
everyNode :: (Node -> Node) -> Node -> Node
everyNode f = go
 where
  go = within . f
  within n = n { skel = case n.skel of
    SAnd xs -> SAnd (map go xs)
    SOr xs -> SOr (map go xs)
    SNot x -> SNot (go x)
    SImplies a b -> SImplies (go a) (go b)
    other -> other }

-- | A guard written @NOT x@ fails where @x@ holds: the pair cancels.
negateNode :: Node -> Node
negateNode n = case n.skel of
  SNot x -> x
  _ -> plain (SNot n)

-- | A node the reading makes up.
plain :: Skel -> Node
plain = Node Nothing Nothing Nothing Nothing Nothing

scanAnd :: Expr Resolved -> [Expr Resolved]
scanAnd = \case
  And _ a b -> scanAnd a <> scanAnd b
  e -> [e]

scanOr :: Expr Resolved -> [Expr Resolved]
scanOr = \case
  Or _ a b -> scanOr a <> scanOr b
  e -> [e]

-- | How many nodes the skeleton has, counting no further than just past the
-- budget, so that refusing an oversized rule costs no more than the budget.
nodeCount :: Int -> Node -> Int
nodeCount budget root = go 0 [root]
 where
  go n _ | n > budget = n
  go n [] = n
  go n (x : rest) = go (n + 1) (children x.skel <> rest)
  children = \case
    SAnd xs -> xs
    SOr xs -> xs
    SNot x -> [x]
    SImplies a b -> [a, b]
    SConst _ -> []
    SAtom _ _ -> []

-- | Does the skeleton 'skeletonOf' draws in normal form have at most this
-- many nodes? Told without drawing it, so that a rule past the budget costs
-- no more than the budget.
--
-- The normal form of an OR of ANDs grows exponentially with its width, and
-- 'skeletonOf' draws all of it before 'nodeCount' could count it: an OR of
-- 22 two-condition ANDs takes 12 GB. 'Transform.simplify' builds the normal
-- form lazily, so it is counted here, node for node as the skeleton has them,
-- only as far as the budget. A row of a BRANCH counts as one node here and
-- may be more once drawn, so this count is never more than 'nodeCount''s.
normalFormWithin :: Int -> Expr Resolved -> Bool
normalFormWithin budget e0 = count 0 (sides (carameliseExprByUnique e0)) <= budget
 where
  sides = \case
    Where _ e _ -> sides e
    Implies _ p q -> [Implies emptyAnno (Transform.simplify p) (Transform.simplify q)]
    e -> [Transform.simplify e]
  count n _ | n > budget = n
  count n [] = n
  count n (x : rest) = case x of
    Where _ y _ -> count n (y : rest)
    And {} -> count (n + 1) (scanAnd x <> rest)
    Or {} -> count (n + 1) (scanOr x <> rest)
    Not _ y -> count (n + 1) (y : rest)
    Implies _ p q -> count (n + 1) (p : q : rest)
    _ -> count (n + 1) rest

-- | Every atom occurrence, in the order met.
atomsOf :: Node -> [(Int, Atom)]
atomsOf n = case n.skel of
  SAnd xs -> concatMap atomsOf xs
  SOr xs -> concatMap atomsOf xs
  SNot x -> atomsOf x
  SImplies a b -> atomsOf a <> atomsOf b
  SConst _ -> []
  SAtom i a -> [(i, a)]

----------------------------------------------------------------------------
-- Formulas
----------------------------------------------------------------------------

-- | A propositional formula over variables @v@, with the seam kept.
data Formula v
  = FTrue
  | FFalse
  | FVar v
  | FNot (Formula v)
  | FAnd [Formula v]
  | FOr [Formula v]
  | FImplies (Formula v) (Formula v)
  deriving stock (Eq, Show, Functor)

-- | The skeleton as a formula, each atom occurrence read through the given
-- function (its occurrence number, or its key, or a variable mapped from
-- either).
formulaOf :: (Int -> Atom -> v) -> Node -> Formula v
formulaOf var n = case n.skel of
  SAnd xs -> FAnd (map (formulaOf var) xs)
  SOr xs -> FOr (map (formulaOf var) xs)
  SNot x -> FNot (formulaOf var x)
  SImplies a b -> FImplies (formulaOf var a) (formulaOf var b)
  SConst True -> FTrue
  SConst False -> FFalse
  SAtom i a -> FVar (var i a)

formulaVars :: Formula v -> [v]
formulaVars = toList'
 where
  toList' = \case
    FTrue -> []
    FFalse -> []
    FVar v -> [v]
    FNot x -> toList' x
    FAnd xs -> concatMap toList' xs
    FOr xs -> concatMap toList' xs
    FImplies a b -> toList' a <> toList' b

mapFormula :: (Formula v -> Formula v) -> Formula v -> Formula v
mapFormula f = \case
  FVar v -> f (FVar v)
  FNot x -> FNot (mapFormula f x)
  FAnd xs -> FAnd (map (mapFormula f) xs)
  FOr xs -> FOr (map (mapFormula f) xs)
  FImplies a b -> FImplies (mapFormula f a) (mapFormula f b)
  other -> other

----------------------------------------------------------------------------
-- Where a condition starts
----------------------------------------------------------------------------

-- | Where the text of an expression starts: its first word, a bracket before it
-- not counted. Not the start of 'rangeOf': the type checker reads an operator
-- as a call and hands the operator's own tokens, its keyword and the brackets
-- around it, to its operands, so that the call still prints as written. The
-- first operand of a group then holds every bracket opened before it, its
-- enclosing groups' too, and the keyword of every NOT it stands first under: in
-- @a AND ((a AND b) OR c)@ the second @a@'s annotation starts at the first of
-- the two brackets, and in @NOT ((a AND b) OR b)@ the first @a@'s at the NOT.
--
-- An operator node so read has the annotation of the call it was read as, a
-- hole for the absent function name and one for its operands. A binary one
-- starts where its first operand does. A NOT starts at its keyword, the last
-- NOT handed to its operand before the operand's own first word, or, for the
-- NOT that @UNLESS@ stands for, which has no keyword, where its operand does.
-- Anything else starts at the earliest element of its own annotation that is
-- not a token handed down to it: an opening bracket, or a NOT and its optional
-- OF. That is its first element, but for a call read from items in a row,
-- which lists its function first wherever the function is written among its
-- inputs.
-- An operator whose first operand is written outside its own text (a
-- parameter or a local definition's use, read through) starts where its own
-- text does.
writtenStart :: Expr Resolved -> Maybe SrcPos
writtenStart e = case operands e of
  Just [operand] ->
    let inner = writtenStart operand
     in case [ r.start
             | AnnoCsn (Just r) cluster <- leading operand
             , any isNot cluster.payload.tokens
             , maybe True (r.start <) inner
             ] of
          [] -> within inner
          keywords -> Just (last keywords)
  Just (operand : _) -> within (writtenStart operand)
  _ -> case mapMaybe ownStart (getAnno e).payload of
    [] -> Nothing
    ps -> Just (minimum ps)
  where
    within inner = case (inner, rangeOf e) of
      (Just p, Just r) | p < r.start || p > r.end -> Just r.start
      _ -> inner
    operands x = case (getAnno x).payload of
      [AnnoHole Nothing, AnnoHole _] -> Just (toListOf (gplate @(Expr Resolved)) x)
      _ -> Nothing
    leading x = case operands x of
      Just (operand : _) -> leading operand
      _ -> takeWhile (\case AnnoCsn {} -> True; AnnoHole _ -> False) (getAnno x).payload
    ownStart = \case
      AnnoHole r -> holeStart <$> r
      AnnoCsn r cluster
        | all handedDown cluster.payload.tokens -> Nothing
        | otherwise -> (.start) <$> r
    holeStart hole =
      case [ p
           | part <- toListOf (gplate @(Expr Resolved)) e
           , fmap (.start) (rangeOf part) == Just hole.start
           , Just p <- [writtenStart part]
           , hole.start <= p && p <= hole.end
           ] of
        p : _ -> p
        [] -> hole.start
    handedDown t = t.payload `elem` [TSymbols TPOpen, TKeywords TKNot, TKeywords TKOf]
    isNot t = t.payload == TKeywords TKNot
