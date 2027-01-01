-- | Building SMT-LIB2 terms that are already simplified: a constant
-- condition, comparison or sum is worked out here, not by the solver.
--
-- This is what makes a rule over known values cheap to write out: a
-- recursion that counts down from 10, or a walk along a list written in the
-- file, takes the branch the evaluator would take and no other, so the script
-- holds the answer and none of the steps ("L4.Prove.Lower").
--
-- A NUMBER is a @Real@. A whole number that comes from a date is an @Int@
-- inside a @to_real@, and 'intView' reads it back, so that what is worked out
-- from dates stays with the integers, where the solver is fast.
module L4.Prove.Fold
  ( tru, fls
  , sNot, sAnd, sOr, sImplies, sIte, sEq, sApp
  , sPlus, sMinus, sTimes, sDivide, sModulo, sCompare
  , sFloor, sCeiling, sTruncate, sIsInt
  , toReal, intView, intLit, floorInt, positive
  , intOffset, intOffsetOf, intPlus
  , Range, rangeOfInt, byRange
  , isConstant
  , symbolsIn
  ) where

import Base
import Data.Ratio (denominator, numerator)
import qualified Data.Set as Set
import qualified Data.Text as Text

import L4.Prove.Smt

tru, fls :: SExpr
tru = Atom "true"
fls = Atom "false"

isConstant :: SExpr -> Bool
isConstant = isJust . readRational

sApp :: Text -> [SExpr] -> SExpr
sApp f [] = Atom f
sApp f xs = SList (Atom f : xs)

----------------------------------------------------------------------------
-- Conditions
----------------------------------------------------------------------------

sNot :: SExpr -> SExpr
sNot = \case
  Atom "true" -> fls
  Atom "false" -> tru
  SList [Atom "not", x] -> x
  x -> SList [Atom "not", x]

sAnd :: [SExpr] -> SExpr
sAnd xs = case nubOrd (filter (/= tru) xs) of
  [] -> tru
  [x] -> x
  ys | fls `elem` ys -> fls
     | otherwise -> SList (Atom "and" : ys)

sOr :: [SExpr] -> SExpr
sOr xs = case nubOrd (filter (/= fls) xs) of
  [] -> fls
  [x] -> x
  ys | tru `elem` ys -> tru
     | otherwise -> SList (Atom "or" : ys)

sImplies :: SExpr -> SExpr -> SExpr
sImplies a b
  | b == tru || a == fls = tru
  | a == tru = b
  | b == fls = sNot a
  | otherwise = SList [Atom "=>", a, b]

sIte :: SExpr -> SExpr -> SExpr -> SExpr
sIte c t e
  | t == e = t
  | c == tru = t
  | c == fls = e
  | t == tru = sOr [c, e]
  | t == fls = sAnd [sNot c, e]
  | e == tru = sImplies c t
  | e == fls = sAnd [c, t]
  | otherwise = SList [Atom "ite", c, t, e]

-- | Equality of two terms of one sort.
sEq :: SExpr -> SExpr -> SExpr
sEq a b
  | a == b = tru
  | Just x <- readRational a, Just y <- readRational b = boolean (x == y)
  | a == tru = b
  | b == tru = a
  | a == fls = sNot b
  | b == fls = sNot a
  | Just (x, y) <- bothInt a b = SList [Atom "=", x, y]
  | otherwise = SList [Atom "=", a, b]

boolean :: Bool -> SExpr
boolean b = if b then tru else fls

----------------------------------------------------------------------------
-- Numbers
----------------------------------------------------------------------------

intLit :: Integer -> SExpr
intLit n | n < 0 = SList [Atom "-", intLit (negate n)]
         | otherwise = Atom (Text.pack (show n))

-- | An @Int@ term as a NUMBER.
toReal :: SExpr -> SExpr
toReal i = case readRational i of
  Just r -> realLit r
  Nothing -> SList [Atom "to_real", i]

-- | A @Real@ term that can only be a whole number, as an @Int@ term.
intView :: SExpr -> Maybe SExpr
intView e
  | Just r <- readRational e = if denominator r == 1 then Just (intLit (numerator r)) else Nothing
  | otherwise = case e of
      SList [Atom "to_real", i] -> Just i
      SList [Atom op, a, b] | op `elem` ["+", "-", "*"] -> (\x y -> SList [Atom op, x, y]) <$> intView a <*> intView b
      SList [Atom "ite", c, a, b] -> (\x y -> SList [Atom "ite", c, x, y]) <$> intView a <*> intView b
      _ -> Nothing

bothInt :: SExpr -> SExpr -> Maybe (SExpr, SExpr)
bothInt a b
  | isConstant a && isConstant b = Nothing
  | otherwise = (,) <$> intView a <*> intView b

-- | The largest whole number no greater than a NUMBER, as an @Int@ term.
-- A NUMBER divided by a positive whole constant is the integers' own division
-- of its floor, because @floor (a / k) = (floor a) div k@ at every a. The
-- solver decides that where it may not decide @to_int@ of the quotient.
floorInt :: SExpr -> SExpr
floorInt e
  | Just r <- readRational e = intLit (floor r)
  | Just i <- intView e = i
  | SList [Atom op, a, b] <- e, op == "+" || op == "-", Just i <- intView b = SList [Atom op, floorInt a, i]
  | SList [Atom "+", a, b] <- e, Just i <- intView a = intPlus i (floorInt b)
  | SList [Atom "/", a, k] <- e, Just n <- positive k = SList [Atom "div", floorInt a, intLit n]
  -- i / (p / q) = (i * q) / p, where i is whole
  | SList [Atom "/", a, k] <- e
  , Just i <- intView a, Just r <- readRational k, r > 0
  = SList [Atom "div", SList [Atom "*", intLit (denominator r), i], intLit (numerator r)]
  | otherwise = SList [Atom "to_int", e]

sFloor, sCeiling :: SExpr -> SExpr
sFloor = toReal . floorInt
sCeiling e
  | Just r <- readRational e = realLit (fromInteger (ceiling r))
  | isJust (intView e) = e
  | otherwise = sMinus (realLit 0) (toReal (floorInt (sMinus (realLit 0) e)))

-- | Toward zero.
sTruncate :: SExpr -> SExpr
sTruncate e
  | Just r <- readRational e = realLit (fromInteger (truncate r))
  | otherwise = sIte (sCompare ">=" e (realLit 0)) (sFloor e) (sCeiling e)

sIsInt :: SExpr -> SExpr
sIsInt e
  | Just r <- readRational e = boolean (denominator r == 1)
  | isJust (intView e) = tru
  | SList [Atom op, a, b] <- e, op == "+" || op == "-", isJust (intView b) = sIsInt a
  | SList [Atom "+", a, b] <- e, isJust (intView a) = sIsInt b
  | otherwise = SList [Atom "is_int", e]

sPlus, sMinus, sTimes, sDivide, sModulo :: SExpr -> SExpr -> SExpr
sPlus a b = case (readRational a, readRational b) of
  (Just x, Just y) -> realLit (x + y)
  (Just x, _) -> offset b x
  (_, Just y) -> offset a y
  _ -> SList [Atom "+", a, b]
sMinus a b = case (readRational a, readRational b) of
  (Just x, Just y) -> realLit (x - y)
  (_, Just y) -> offset a (negate y)
  _ | a == b -> realLit 0
    | otherwise -> SList [Atom "-", a, b]
sTimes a b = case (readRational a, readRational b) of
  (Just x, Just y) -> realLit (x * y)
  (Just 1, _) -> b
  (_, Just 1) -> a
  (Just 0, _) -> realLit 0
  (_, Just 0) -> realLit 0
  _ -> SList [Atom "*", a, b]
-- | The divisor is not 0 where the result is read.
sDivide a b = case (readRational a, readRational b) of
  (_, Just 0) -> realLit 1
  (Just x, Just y) -> realLit (x / y)
  (_, Just 1) -> a
  _ -> SList [Atom "/", a, b]
-- | Floor-modulo of two whole numbers: the sign follows the divisor, as
-- Haskell's 'mod', and the evaluator's. By a positive whole constant it is the
-- integers' own remainder, which the solver decides where it may not decide
-- @to_int@; of what is not whole there is none, so that its floor stands in.
sModulo a b = case (readRational a, readRational b) of
  (_, Just 0) -> realLit 0
  (Just x, Just y) | denominator x == 1, denominator y == 1 -> realLit (fromInteger (numerator x `mod` numerator y))
  (_, Just y) | y > 0, denominator y == 1 -> toReal (SList [Atom "mod", floorInt a, intLit (numerator y)])
  _ -> sMinus a (sTimes b (toReal (floorInt (sDivide a b))))

-- | A term plus a constant, with the constants of @x + 1 + 1@ added up, so
-- that two ways to the same step of a count are one term.
offset :: SExpr -> Rational -> SExpr
offset a c = case a of
  SList [Atom "+", x, k] | Just r <- readRational k -> plus x (r + c)
  SList [Atom "-", x, k] | Just r <- readRational k -> plus x (c - r)
  _ -> plus a c
 where
  plus x r
    | r == 0 = x
    | r > 0 = SList [Atom "+", x, realLit r]
    | otherwise = SList [Atom "-", x, realLit (negate r)]

-- | An @Int@ term plus so many.
intOffset :: SExpr -> Integer -> SExpr
intOffset a k
  | Just r <- readRational a = intLit (numerator r + k)
  | k == 0 = a
  | k > 0 = SList [Atom "+", a, intLit k]
  | otherwise = SList [Atom "-", a, intLit (negate k)]

intPlus :: SExpr -> SExpr -> SExpr
intPlus a b
  | Just x <- readRational a = intOffset b (numerator x)
  | Just y <- readRational b = intOffset a (numerator y)
  | otherwise = SList [Atom "+", a, b]

-- | What an @Int@ term adds a constant to, and the constant.
intOffsetOf :: SExpr -> (SExpr, Integer)
intOffsetOf = \case
  SList [Atom "+", a, k] | Just n <- whole k -> (a, n)
  SList [Atom "-", a, k] | Just n <- whole k -> (a, negate n)
  a -> (a, 0)

-- | A constant that is a whole number.
whole :: SExpr -> Maybe Integer
whole k = readRational k >>= \r -> numerator r <$ guard (denominator r == 1)

-- | The least and the most a whole number can be.
type Range = (Integer, Integer)

-- | ... given that of the names it reads.
rangeOfInt :: (Text -> Maybe Range) -> SExpr -> Maybe Range
rangeOfInt named = go
 where
  go e = case e of
    _ | Just k <- whole e -> Just (k, k)
    Atom name -> named name
    SList [Atom "+", a, b] -> (\(l, h) (l', h') -> (l + l', h + h')) <$> go a <*> go b
    SList [Atom "-", a, b] -> (\(l, h) (l', h') -> (l - h', h - l')) <$> go a <*> go b
    SList [Atom "*", a, b] | Just k <- whole a -> times k <$> go b
                           | Just k <- whole b -> times k <$> go a
    SList [Atom "div", a, b] | Just k <- positive b -> bimap (`div` k) (`div` k) <$> go a
    SList [Atom "mod", _, b] | Just k <- positive b -> Just (0, k - 1)
    SList [Atom "ite", _, a, b] -> (\(l, h) (l', h') -> (min l l', max h h')) <$> go a <*> go b
    _ -> Nothing
  times k (l, h) = (min (k * l) (k * h), max (k * l) (k * h))

-- | A constant that is a whole number of 1 or more.
positive :: SExpr -> Maybe Integer
positive k = whole k >>= \n -> n <$ guard (n > 0)

-- | A term as far as the ranges of whole numbers decide it: 0 for a month less
-- one, divided by 12.
byRange :: (SExpr -> Maybe Range) -> SExpr -> SExpr
byRange range e = case e of
  SList [Atom "div", a, b] | Just (q, _) <- quotient a b -> intLit q
  SList [Atom "mod", a, b] | Just (q, k) <- quotient a b -> intOffset a (negate (q * k))
  SList [Atom op, a, b] | Just (l, h) <- range (SList [Atom "-", a, b]) -> case op of
    "<" | h < 0 -> tru
        | l >= 0 -> fls
    "<=" | h <= 0 -> tru
         | l > 0 -> fls
    ">" | l > 0 -> tru
        | h <= 0 -> fls
    ">=" | l >= 0 -> tru
         | h < 0 -> fls
    "=" | h < 0 || l > 0 -> fls
    _ -> e
  _ -> e
 where
  quotient a b = do
    k <- positive b
    (l, h) <- range a
    guard (l `div` k == h `div` k)
    pure (l `div` k, k)

-- | @<@, @<=@, @>@ or @>=@ of two numbers.
sCompare :: Text -> SExpr -> SExpr -> SExpr
sCompare op a b
  | Just x <- readRational a, Just y <- readRational b = boolean (holds x y)
  | a == b = boolean (op `elem` ["<=", ">="])
  | Just (x, y) <- bothInt a b = SList [Atom op, x, y]
  | otherwise = SList [Atom op, a, b]
 where
  holds x y = case op of
    "<" -> x < y
    "<=" -> x <= y
    ">" -> x > y
    _ -> x >= y

symbolsIn :: SExpr -> Set Text
symbolsIn = go Set.empty
 where
  go acc = \case
    Atom a -> Set.insert a acc
    SList xs -> foldl' go acc xs
