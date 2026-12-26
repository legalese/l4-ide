-- | The points @l4 prove@ asks the evaluator at, when it checks a proof.
--
-- A proof (the solver's @unsat@) is only as good as the encoding it is about,
-- so the evaluator, which does the sums itself, is asked at a few values and
-- must say TRUE at each (see "L4.Prove.Engine").
-- There are few of them (64 for the inputs of an assertion), so what they hold
-- is what a wrong encoding is found by, and this module is where that is
-- decided, once, for every level: the values of a number, the values of a choice,
-- and the combination of the values of several inputs, or of several fields of
-- one record, into points.
-- Everything here is pure and works on positions in lists, so that it can be
-- tested without a solver, an evaluator or a syntax tree.
--
-- == The guarantees
--
-- A "factor" is an input of an assertion, or a field of a record: something
-- with a list of values.
-- 'combineRows' @limit lens@ is the positions of the points: one row per point,
-- one position in the factor's own list for each factor.
-- With @m@ factors whose lists have @n_1 .. n_m@ values (each at least one),
-- @L@ = @limit@ and @q@ = 'pairModulus' @m@ (3 for 2 or 3 factors, 5 for 4 or
-- 5, 7 for 6 or 7, and 0, meaning no pair rows, for one factor and for 8 or
-- more):
--
-- [Every combination.]
--     If @n_1 * ... * n_m <= L@ every combination is a row.
--     The rest is for a product over @L@.
--
-- [G1: each factor's first values.]
--     Every factor takes each of its first @min (n_j, k)@ values, where
--     @k = L - q * (q - 1)@ (58 for 2 or 3 factors, 44 for 4 or 5, 22 for 6 or
--     7, and @L@ for one and for 8 or more, at @L = 64@).
--     It is so for the rows with the same position in every factor ("aligned"
--     rows), which are kept for the first @k@ positions.
--
-- [G2: equal and different.]
--     With at most seven factors, any two factors whose lists have the same
--     length, at least two, take the same value at some row and different values
--     at another.
--
-- [G4: pairs of first values.]
--     With at most seven factors, any two factors @j@ and @j'@ take every pair
--     of positions in @[0, min (q, n_j)) x [0, min (q, n_j'))@ at some row.
--     (G2 is the case of one list, and so is the next.)
--
-- [G3: a choice.]
--     The values of a choice are those of its options taken in turn
--     ('roundRobin'), so among its first @c@ values, for @c@ options that each
--     have a value, there is one of every option, and G1 puts them in every
--     factor that holds the choice (when @c <= k@).
--     Two factors of one choice take the same option at some row and different
--     options at another (G2 and G4, because two neighbours of the list are two
--     options), and a choice beside another factor meets every option, among
--     its first @q@ values, with each of the other's first @q@ (G4), which is
--     every option when it has at most @q@.
--
-- [G5: the values of a number.]
--     'numberOrder' puts zero and a half first, then the smallest and the
--     largest number written, so every prefix of four or more values holds a
--     zero, a fraction, and both ends of the range written; and every prefix
--     holds the numbers written in an order that spreads over their range:
--     with @p@ of @N@ numbers taken, no two neighbours among them are more than
--     @ceiling (2 * (N - 1) / (p - 1))@ places apart.
--
-- [G7: the values of a date.]
--     'dateOrder' puts a leap day and a day in the year 0 first, then the dates
--     the rule writes (in an order that spreads over their range, as G5 says of
--     numbers), the day before and the day after each of them, and then the
--     days on either side of the ends of months and years that a calendar gets
--     wrong: 28 and 29 February of a leap year, 28 February and 1 March of a
--     year that is not one, 31 December and 1 January, the century years 1900
--     (not a leap year) and 2000 (one), and years at or before zero.
--     So every prefix of two or more values holds a leap day and a year of zero
--     or less, and a date the rule writes is among the first values as soon as
--     the two before it are.
--
-- [G6: determinism.]
--     No function here reads anything but its arguments, and the hash that
--     fills the rest of the rows is a fixed function: the points are the same on
--     every run.
--
-- What is not guaranteed, because 64 points cannot: a number held by a factor
-- past its first @k@ values, which is why 'numberOrder' puts the ones that
-- matter first; an option of a choice past a factor's first @k@ values, so a
-- choice of more than @k@ options is never tried at the later ones; a choice
-- held in a record can miss an option even when it has at most @k@, whether
-- or not other factors are beside it, because the record's other rows go among
-- the aligned ones and its options spread over about twice as many positions;
-- two choices held in one record can miss a pair of options; a pair
-- of positions past the first @q@; a combination of three factors; any pair of
-- factors, or of the fields of one record, when there are 8 or more, which may
-- then be equal at every row; and inside a choice the share of each option is
-- @k / c@ values, so a choice held by an option can miss its later options.
--
-- Decided by Claude 2026-12-04, pending Meng's review: this design, and each
-- number in it (the @q@ for each count of factors, which is the smallest prime
-- that is at least 3 and at least the number of factors, the 4096 hashed
-- candidates, the order of the values of a number).
module L4.Prove.Sample
  ( numberOrder
  , dateOrder
  , validDate
  , previousDay
  , nextDay
  , spreadOrder
  , roundRobin
  , combineRows
  , combineValues
  , combineSeqs
  , pairModulus
  , alignedPrefix
  , mixHash
  ) where

import Base
import Data.Bits (shiftR, xor)
import qualified Data.Map.Strict as Map
import qualified Data.Sequence as Seq
import qualified Data.Set as Set

-- | The values of a number, given the numbers a rule writes: zero and a half;
-- the smallest and the largest number written, and then the rest of them, in
-- an order whose every beginning is spread across the whole of their range
-- ('spreadOrder'); a third and a seventh either side of zero and the other
-- half; the whole number either side of each number written, and a half either
-- side of each (both in the same spread order); the midpoint of each pair of
-- neighbours.
-- The order matters because a check reads a list from its start, and only so
-- far: a rule that is wrong only AT a number it writes (a boundary, say) is
-- caught if the number is among the values it reads, zero and the halves are
-- what a wrong encoding behind an @ISINTEGER@ guard cannot hide from (with only
-- 0 and +-1, a wrong @proved@ survived the check), and they come before the
-- numbers so that they are tried however many numbers the rule writes.
-- A number is sampled as it is written: @5%@ at 5, and @0 MINUS 5@ at 0 and 5.
numberOrder :: [Rational] -> [Rational]
numberOrder written = nubOrd (start <> spreadNs <> fractions <> neighbours <> halves <> midpoints)
 where
  ascending = Set.toAscList (Set.fromList written)
  spreadNs = spreadOrder ascending
  start = [0, 1 / 2]
  -- thirds and sevenths as well as halves: a bug behind `ISINTEGER (x
  -- TIMES 2)` (or TIMES 4) passes every multiple of 1/2
  fractions = [-1 / 2, 1 / 3, -1 / 3, 1 / 7, -1 / 7]
  neighbours = concat [ [r - 1, r + 1] | r <- spreadNs ]
  halves = concat [ [r + 1 / 2, r - 1 / 2] | r <- spreadNs ]
  midpoints = zipWith (\a b -> (a + b) / 2) ascending (drop 1 ascending)

-- | The values of a DATE, given the dates a rule writes (a day, a month and a
-- year, each a whole number; one that is not a date is left out): a leap day and
-- a day of the year 0; then the dates written, in an order whose every beginning
-- is spread across their range ('spreadOrder'), and the day before and the day
-- after each of them, computed across the ends of months and years
-- ('previousDay', 'nextDay'); then the days on either side of the ends of
-- months and years that a calendar gets wrong ('calendarEdges').
-- A date is sampled as it is written: @DATE_FROM_DMY 4 7 2027@ at 4 July 2027.
dateOrder :: [(Integer, Integer, Integer)] -> [(Integer, Integer, Integer)]
dateOrder written = filter isDate (nubOrd (start <> spreadWs <> neighbours <> calendarEdges))
 where
  isDate (d, m, y) = validDate d m y
  ascending = sortOn (\(d, m, y) -> (y, m, d)) (filter isDate (nubOrd written))
  spreadWs = spreadOrder ascending
  start = [(29, 2, 2000), (1, 1, 0)]
  neighbours = concat [ [previousDay t, nextDay t] | t <- spreadWs ]

-- | The days on either side of the ends of months and years that a calendar
-- gets wrong: 28 and 29 February of a leap year (2024) and 1 March after them;
-- 28 February and 1 March of a year that is not one (2023); 31 December and 1
-- January; 1900, which 100 divides and 400 does not, and 2000, which 400 divides;
-- and years at or before zero (year 0 is a leap year; so is -4, and -1 is not).
calendarEdges :: [(Integer, Integer, Integer)]
calendarEdges =
  [ (28, 2, 2024), (29, 2, 2024), (1, 3, 2024)
  , (28, 2, 2023), (1, 3, 2023)
  , (31, 12, 2023), (1, 1, 2024)
  , (28, 2, 1900), (1, 3, 1900)
  , (28, 2, 2000), (1, 3, 2000)
  , (31, 12, -1), (28, 2, -1), (1, 3, -1), (29, 2, 0), (1, 3, 0), (29, 2, -4)
  ]

-- | Is this day, month and year a date of the Gregorian calendar, in any year
-- (the evaluator accepts every whole number as one)?
validDate :: Integer -> Integer -> Integer -> Bool
validDate d m y = m >= 1 && m <= 12 && d >= 1 && d <= daysInMonth m y

daysInMonth :: Integer -> Integer -> Integer
daysInMonth m y
  | m == 2 = if leap then 29 else 28
  | m `elem` [4, 6, 9, 11] = 30
  | otherwise = 31
 where
  -- floor-modulo, as the evaluator's, so that a year before zero is read as it is
  leap = (y `mod` 4 == 0 && y `mod` 100 /= 0) || y `mod` 400 == 0

-- | The day before a date, across the end of a month and of a year.
previousDay :: (Integer, Integer, Integer) -> (Integer, Integer, Integer)
previousDay (d, m, y)
  | d > 1 = (d - 1, m, y)
  | m > 1 = (daysInMonth (m - 1) y, m - 1, y)
  | otherwise = (31, 12, y - 1)

-- | The day after a date, across the end of a month and of a year.
nextDay :: (Integer, Integer, Integer) -> (Integer, Integer, Integer)
nextDay (d, m, y)
  | d < daysInMonth m y = (d + 1, m, y)
  | m < 12 = (1, m + 1, y)
  | otherwise = (1, 1, y + 1)

-- | A list in an order whose every beginning is spread across the whole of it:
-- the first and the last, then the middle, then the middles of each half, and
-- so on. @spreadOrder [1 .. 9]@ begins @1, 9, 5, 3, 7@.
spreadOrder :: [a] -> [a]
spreadOrder [] = []
spreadOrder xs = map (byPos Map.!) (nubOrd (0 : (n - 1) : go [(0, n - 1)]))
 where
  n = length xs
  byPos = Map.fromList (zip [0 :: Int ..] xs)
  go [] = []
  go ivs = [ mid lo hi | (lo, hi) <- ivs' ] <> go (concat [ [(lo, mid lo hi), (mid lo hi, hi)] | (lo, hi) <- ivs' ])
   where ivs' = [ iv | iv@(lo, hi) <- ivs, hi - lo > 1 ]
  mid lo hi = (lo + hi) `div` 2

-- | The values of several lists taken in turn: the first of each, then the
-- second of each, and so on, a list that has run out being skipped.
roundRobin :: [[a]] -> [a]
roundRobin = concat . transpose

-- | The smallest prime that is at least 3 and at least @m@, so that every two of
-- @m@ factors take each pair of their first @q@ values: 3 for two or three
-- factors, 5 for four or five, 7 for six or seven. Zero, meaning no such rows,
-- for one factor (it has no pair), and for eight or more (the rows would not
-- fit).
pairModulus :: Int -> Int
pairModulus m
  | m < 2 || m > 7 = 0
  | m <= 3 = 3
  | m <= 5 = 5
  | otherwise = 7

-- | The number of leading positions of each factor's list (G1) that
-- 'combineRows' reaches, when the product of the lengths is over the limit.
alignedPrefix :: Int -> Int -> Int
alignedPrefix limit m = limit - q * (q - 1) where q = pairModulus m

-- | The positions of the points, one row per point and one position in its own
-- list for each factor. See the guarantees at the top of this module.
--
-- With a product of lengths over @limit@, the rows are, in this order:
-- aligned rows (the same position in every factor, wrapping round a shorter
-- list) with the pair rows alternating among them, one and one while both last,
-- up to @limit@ rows in all;
-- and then rows from a fixed hash, and, if even those leave the count short,
-- every combination in order, until there are @limit@ different rows.
-- The pair rows are @q * (q - 1)@ of the rows of an orthogonal array: row @(i,
-- t)@, for @t@ from 1 to @q - 1@ and @i@ from 0 to @q - 1@, puts factor @j@ at
-- position @(i + t * j) mod q@, which for a prime @q@ at least the number of
-- factors takes every pair of positions below @q@ in every two factors.
-- Different rows are different lists of positions: no printed value is looked at.
combineRows :: Int -> [Int] -> [[Int]]
combineRows limit ns
  | null ns = [[]]
  | any (<= 0) ns = []
  | combos <= toInteger limit =
      take limit (nubOrd (alternate aligned [ r | r <- allRows, Set.notMember r alignedSet ]))
  | otherwise = take limit (nubOrd (front <> hashRows <> inOrder))
 where
  combos = product (map toInteger ns)
  longest = maximum ns
  aligned = [ [ i `mod` n | n <- ns ] | i <- [0 .. longest - 1] ]
  alignedSet = Set.fromList (take limit aligned)
  allRows = mapM (\n -> [0 .. n - 1]) ns
  q = pairModulus (length ns)
  pairRows =
    nubOrd
      [ [ ((i + t * j) `mod` q) `mod` n | (j, n) <- zip [0 :: Int ..] ns ]
      | q > 0, t <- [1 .. q - 1], i <- [0 .. q - 1] ]
  pairExtra = [ r | r <- pairRows, Set.notMember r alignedSet ]
  room = max 0 (limit - length pairExtra)
  front = alternate (take room aligned) pairExtra
  hashRows =
    [ [ fromInteger (mixHash k (toInteger j) `mod` toInteger n) | (j, n) <- zip [0 :: Int ..] ns ]
    | k <- [0 .. 4095] ]
  -- the combinations in order of their number, the first factor moving fastest
  inOrder =
    [ [ fromInteger ((k `div` stride) `mod` toInteger n) | (stride, n) <- zip strides ns ]
    | k <- [0 .. 65535 :: Integer] ]
  strides = scanl (\s n -> s * toInteger n) 1 ns

-- | The values of each factor at the positions of each row. The rows come from
-- 'combineRows' @limit@ of the lengths of the lists.
combineValues :: Int -> [[a]] -> [[a]]
combineValues limit = combineSeqs limit . map Seq.fromList

-- | 'combineValues' over lists that are already sequences: their lengths cost
-- nothing and each value is read where a row says, so a list that many records
-- share is made into a sequence once, not once for each record that holds it.
combineSeqs :: Int -> [Seq.Seq a] -> [[a]]
combineSeqs limit seqs =
  [ zipWith Seq.index seqs row | row <- combineRows limit (map Seq.length seqs) ]

-- | Two lists, one element of each in turn, then what is left of the longer.
-- The pair rows go among the aligned rows this way and not spread out, so that
-- they are early: a record's rows are read from their start by whatever holds
-- the record, and a prefix of a dozen rows must hold them.
alternate :: [a] -> [a] -> [a]
alternate (x : xs) (y : ys) = x : y : alternate xs ys
alternate xs [] = xs
alternate [] ys = ys

-- | A number from a point's number and a factor's: the mixing step of
-- SplitMix64 applied to a seed made of both. Fixed, so the points are the same
-- on every run. The step is not linear, so the numbers of different factors at
-- the same point are not a constant apart (a linear step kept two factors a
-- fixed distance apart, and two of nine values each met 54 of their 81 pairs,
-- by calculation).
mixHash :: Integer -> Integer -> Integer
mixHash k j = z3
 where
  word = 18446744073709551616 :: Integer
  z0 = ((k * 64 + j + 1) * 11400714819323198485) `mod` word
  z1 = ((z0 `xor` (z0 `shiftR` 30)) * 13787848793156543929) `mod` word
  z2 = ((z1 `xor` (z1 `shiftR` 27)) * 10723151780598845931) `mod` word
  z3 = z2 `xor` (z2 `shiftR` 31)
