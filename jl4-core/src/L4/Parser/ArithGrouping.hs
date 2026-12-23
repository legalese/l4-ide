-- | Where the layout of arithmetic over several lines changes its value
-- (legalese/l4-ide#1234).
--
-- An expression that runs over more than one line is grouped by the columns
-- of its operators and not by precedence ('L4.Parser.combine'): an operator
-- further right than the one before it, or at the end of a line, takes its
-- neighbours first. That is deliberate for @AND@ and @OR@. For arithmetic it
-- is a wrong sum, with no message: @200 TIMES 1 PLUS@ with @7@ on the next
-- line is @200 TIMES (1 PLUS 7)@, which is 1600 and not 207.
--
-- This module takes the two groupings of the same operands and operators, the
-- one the layout gives and the one that precedence gives, as on one line, and
-- says where they differ in a way that can change a value. It reads the
-- expressions as trees over their operands ('Grouping'), and does not look at
-- source text. The parser builds both trees with its own 'L4.Parser.combine',
-- the second with every operator on one line, so the layout's grouping is the
-- parser's own.
--
-- An operand is one unit, whatever it is. An operand that takes what follows it
-- when everything is on one line (the last input of a call with @OF@, the
-- @ELSE@ branch of an @IF@, the last arm of a @BRANCH@) is not looked into, so
-- a line that starts with an operator after such an operand is not compared
-- with what one line would make of it: there the layout does what it says, and
-- that is a limit of this check, not a grouping it names.
--
-- What is compared is each maximal run of arithmetic operators: a tree of
-- @PLUS@, @MINUS@, @TIMES@, @DIVIDED BY@ and @MODULO@ whose parent, if any, is
-- another kind of operator. Where @AND@, @OR@, a comparison or @FOLLOWED BY@
-- is grouped differently, nothing is said: for @AND@ and @OR@ that is what
-- the layout is for (`doc/reference/operators/logical.md`, "Several lines").
--
-- Two groupings of one run are the same value when they are the same tree,
-- or when @PLUS@, @MINUS@, @TIMES@ and @DIVIDED BY@ over the same operands give
-- the same rational number at every one of a fixed set of points
-- ('equivalent'): @a PLUS (b MINUS c)@ and @(a PLUS b) MINUS c@, or
-- @a TIMES (b TIMES c)@ and @(a TIMES b) TIMES c@, are not a change. A run
-- with @MODULO@ in it is the same only if it is the same tree. Where the
-- points cannot decide (a division by zero at all of them), the groupings are
-- taken to differ: a doubtful case is a warning, never silence.
module L4.Parser.ArithGrouping
  ( ArithOp (..)
  , OpKind (..)
  , Grouping (..)
  , opKindOf
  , operandRange
  , ArithChange (..)
  , arithChanges
  , equivalent
    -- * The groupings as text
  , ArithTree (..)
  , arithTree
  ) where

import Base
import Data.Ratio ((%))

import L4.Annotation (emptyAnno)
import L4.Syntax

-- | An arithmetic operator.
data ArithOp = Add | Subtract | Multiply | Divide | Remainder
  deriving stock (Eq, Ord, Show)

-- | What an operator is, as far as this check goes: arithmetic, or something
-- else, which carries its word for a message.
data OpKind
  = Arithmetic ArithOp
  | Connective Text
  deriving stock (Eq, Show)

-- | The grouping of an expression's operands: its operands, numbered from
-- the left, and what joins them.
data Grouping n
  = Operand !Int (Expr n)
  | Apply !OpKind (Grouping n) (Grouping n)

-- | What an operator of the parser is. The parser's operator is a function,
-- and what it builds says which operator it is.
opKindOf :: (Expr n -> Expr n -> Expr n) -> OpKind
opKindOf op = case op placeholder placeholder of
  Plus {}      -> Arithmetic Add
  Minus {}     -> Arithmetic Subtract
  Times {}     -> Arithmetic Multiply
  DividedBy {} -> Arithmetic Divide
  Modulo {}    -> Arithmetic Remainder
  And {}       -> Connective "AND"
  Or {}        -> Connective "OR"
  Implies {}   -> Connective "IMPLIES"
  RAnd {}      -> Connective "RAND"
  ROr {}       -> Connective "ROR"
  Equals {}    -> Connective "EQUALS"
  Lt {}        -> Connective "LESS THAN"
  Gt {}        -> Connective "GREATER THAN"
  Leq {}       -> Connective "AT MOST"
  Geq {}       -> Connective "AT LEAST"
  Cons {}      -> Connective "FOLLOWED BY"
  Not {}       -> Connective "UNLESS"
  _            -> Connective "…"
 where
  placeholder = Lit emptyAnno (StringLit emptyAnno "")

-- | The first and the last operand a grouping covers.
operandRange :: Grouping n -> (Int, Int)
operandRange = \ case
  Operand i _ -> (i, i)
  Apply _ l r -> (fst (operandRange l), snd (operandRange r))

-- | A place where the layout and precedence, as on one line, group the same
-- operands differently: the two trees over the same operands.
data ArithChange n = ArithChange
  { byLayout :: Grouping n
  , onOneLine :: Grouping n
  }

-- | The places where the layout's grouping and the grouping by precedence of the
-- same operands differ in what arithmetic they do. Given in source order.
arithChanges :: Grouping n -> Grouping n -> [ArithChange n]
arithChanges layout oneLine =
  sortOn (fst . operandRange . (.byLayout)) (same <> others)
 where
  rl = regions layout
  rf = regions oneLine
  -- a run in both, over the same operands, that is not the same value
  same =
    [ ArithChange a b
    | (i, a) <- rl
    , Just b <- [lookup i rf]
    , not (equivalent a b)
    ]
  -- a run in one and not in the other: the operators around it are grouped
  -- otherwise, so what the run is has changed
  unmatched = [ i | (i, _) <- rl, isNothing (lookup i rf) ] <> [ i | (i, _) <- rf, isNothing (lookup i rl) ]
  others = case unmatched of
    [] -> []
    is ->
      let lo = minimum (fmap fst is)
          hi = maximum (fmap snd is)
      in [ ArithChange (covering lo hi layout) (covering lo hi oneLine) ]

-- | The maximal runs of arithmetic operators, with the operands they cover.
regions :: Grouping n -> [((Int, Int), Grouping n)]
regions = \ case
  Operand {} -> []
  g@(Apply (Arithmetic _) _ _) -> [(operandRange g, g)]
  Apply (Connective _) l r -> regions l <> regions r

-- | The smallest subtree that covers the operands from @lo@ to @hi@.
covering :: Int -> Int -> Grouping n -> Grouping n
covering lo hi g = case g of
  Apply _ l r
    | within l -> covering lo hi l
    | within r -> covering lo hi r
  _ -> g
 where
  within t = let (a, b) = operandRange t in a <= lo && hi <= b

-- | Do two groupings of the same operands have the same value?
equivalent :: Grouping n -> Grouping n -> Bool
equivalent a b = sameTree a b || sameValue
 where
  trials = [1 .. 8 :: Int]
  sameValue =
    let pairs = [ (x, y) | k <- trials, Just x <- [evalAt k a], Just y <- [evalAt k b] ]
    in length pairs >= 4 && all (uncurry (==)) pairs

sameTree :: Grouping n -> Grouping n -> Bool
sameTree (Operand i _) (Operand j _) = i == j
sameTree (Apply k l r) (Apply k' l' r') = k == k' && sameTree l l' && sameTree r r'
sameTree _ _ = False

-- | The value of a run of @PLUS@, @MINUS@, @TIMES@ and @DIVIDED BY@ with each
-- operand a fixed rational number, one for each trial and operand. 'Nothing'
-- where it is not defined there: a division by zero, a @MODULO@, or an
-- operator that is not arithmetic.
evalAt :: Int -> Grouping n -> Maybe Rational
evalAt k = \ case
  Operand i _ -> Just (operandValue k i)
  Apply (Arithmetic o) l r -> do
    x <- evalAt k l
    y <- evalAt k r
    case o of
      Add -> Just (x + y)
      Subtract -> Just (x - y)
      Multiply -> Just (x * y)
      Divide | y == 0 -> Nothing
             | otherwise -> Just (x / y)
      Remainder -> Nothing
  Apply (Connective _) _ _ -> Nothing

-- | A nonzero rational for an operand in a trial: ratios of numbers that a
-- multiplicative hash spreads over 1 to 9973, so that two operands of one run
-- do not share a value at every trial.
operandValue :: Int -> Int -> Rational
operandValue k i = toInteger (h (2 * i + 1) k) % toInteger (h (2 * i + 2) (k + 3))
 where
  h a b = 1 + ((a * 2654435761 + b * 40503 + a * b * 97) `mod` 9973)

-- ----------------------------------------------------------------------------
-- The groupings as text

-- | A grouping for a message: operands as they are, and each operator by its
-- word.
data ArithTree
  = ArithOperand (Expr Name)
  | ArithNode Text ArithTree ArithTree
  deriving stock (Show, Eq)

-- | The tree of a grouping.
arithTree :: Grouping Name -> ArithTree
arithTree = \ case
  Operand _ e -> ArithOperand e
  Apply k l r -> ArithNode (opWord k) (arithTree l) (arithTree r)

opWord :: OpKind -> Text
opWord = \ case
  Arithmetic Add -> "PLUS"
  Arithmetic Subtract -> "MINUS"
  Arithmetic Multiply -> "TIMES"
  Arithmetic Divide -> "DIVIDED BY"
  Arithmetic Remainder -> "MODULO"
  Connective w -> w
