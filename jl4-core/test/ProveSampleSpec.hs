-- | The guarantees of "L4.Prove.Sample", each tested over the pure functions the
-- binary calls, in loops over the number of factors, the lengths of their lists
-- (odd and even) and the number of numbers a rule writes; then the composition
-- of the levels (numbers, the options of a choice, the fields of a record, the
-- inputs of an assertion), because the failures of the earlier rounds were of
-- two levels that each did what it said.
-- These tests need no solver and no syntax tree.
module ProveSampleSpec (spec) where

import Control.Monad (forM_)
import Data.List (nub, sort)
import qualified Data.Sequence as Seq
import qualified Data.Set as Set
import Test.Hspec

import L4.Prove.Sample

-- | The limit on the points of an assertion.
limit :: Int
limit = 64

rows :: [Int] -> [[Int]]
rows = combineRows limit

-- | The positions factor @j@ takes.
takes :: [[Int]] -> Int -> Set.Set Int
takes rs j = Set.fromList [ r !! j | r <- rs ]

-- | Whether every combination fits.
fits :: [Int] -> Bool
fits lens = product (map toInteger lens) <= toInteger limit

-- | G1's @k@: how many leading positions of each factor are taken.
reached :: [Int] -> Int
reached lens
  | fits lens = maxBound
  | otherwise = alignedPrefix limit (length lens)

-- | Lengths of lists, odd and even, short and long, for @m@ factors; several
-- shapes of mix, so that no list is the longest by accident.
lengthFamilies :: Int -> [[Int]]
lengthFamilies m =
  [ replicate m n | n <- [1 .. 70] ++ [100, 101, 256, 257] ]
    ++ [ take m (cycle xs) | xs <- [[9, 10], [64, 9, 11], [2, 90], [3, 3, 25], [7, 30, 8, 31], [100, 2, 101, 3, 59, 60, 61]] ]

-- | The numbers a rule writes, @n@ of them.
writtenNumbers :: Int -> [Rational]
writtenNumbers n = [ fromIntegral (1000 * (i :: Int)) | i <- [1 .. n] ]

spec :: Spec
spec = describe "L4.Prove.Sample" $ do
  describe "combineRows" $ do
    it "is every combination when the product fits, and 64 different rows when it does not" $
      sequence_
        [ do
            let rs = rows lens
            length rs `shouldBe` length (nub rs)
            if fits lens
              then do
                length rs `shouldBe` product lens
                Set.fromList rs `shouldBe` Set.fromList (mapM (\n -> [0 .. n - 1]) lens)
              else length rs `shouldBe` limit
        | m <- [1 .. 8], lens <- lengthFamilies m ]

    it "has one row for no factors, and none for a factor with no values" $ do
      rows [] `shouldBe` [[]]
      rows [3, 0, 4] `shouldBe` []

    -- G1
    it "G1: gives every factor each of its first min(length, k) values, k = 64 - q(q-1)" $ do
      map (alignedPrefix limit) [1 .. 9] `shouldBe` [64, 58, 58, 44, 44, 22, 22, 64, 64]
      sequence_
        [ sequence_
            [ [0 .. min n (reached lens) - 1] `shouldSatisfy` all (`Set.member` takes rs j)
            | (j, n) <- zip [0 ..] lens ]
        | m <- [1 .. 8], lens <- lengthFamilies m, let rs = rows lens ]

    -- G2
    it "G2: gives two factors over one list the same value at some row and different values at another, up to seven factors" $
      sequence_
        [ sequence_
            [ do
                any (\r -> r !! j == r !! j') rs `shouldBe` True
                any (\r -> r !! j /= r !! j') rs `shouldBe` True
            | j <- [0 .. m - 1], j' <- [j + 1 .. m - 1], lens !! j == lens !! j', lens !! j >= 2 ]
        | m <- [2 .. 7], lens <- lengthFamilies m, let rs = rows lens ]

    -- G4
    it "G4: gives every two factors each pair of their first values below q, up to seven factors" $
      sequence_
        [ sequence_
            [ [ (a, b) | a <- [0 .. min q (lens !! j) - 1], b <- [0 .. min q (lens !! j') - 1] ]
                `shouldSatisfy` all (`Set.member` pairsOf rs j j')
            | j <- [0 .. m - 1], j' <- [0 .. m - 1], j /= j' ]
        | m <- [2 .. 7], lens <- lengthFamilies m, let rs = rows lens, let q = pairModulus m ]

    -- G6
    it "combines sequences as it combines the lists they were made from" $
      forM_ [ lens | m <- [1 .. 4], lens <- lengthFamilies m ] \lens ->
        let lists = [ [ (j, i) | i <- [0 .. n - 1] ] | (j, n) <- zip [0 :: Int ..] lens ]
        in combineSeqs limit (map Seq.fromList lists) `shouldBe` combineValues limit lists

    it "G6: gives the same rows on every call, and the rows the hash makes are pinned" $ do
      rows [5, 5, 5, 5] `shouldBe` rows [5, 5, 5, 5]
      -- lists too short for aligned and pair rows to fill the 64: the rest is the hash's
      length (rows [5, 5, 5, 5]) `shouldBe` limit
      drop 59 (rows [5, 5, 5, 5])
        `shouldBe` [[3, 1, 1, 4], [4, 0, 4, 1], [2, 2, 4, 1], [4, 2, 1, 2], [2, 4, 3, 0]]
      mixHash 0 0 `shouldBe` 16294208416658607535
      mixHash 0 1 `shouldBe` 7960286522194355700

  describe "numberOrder" $ do
    -- G5
    it "G5: begins with zero and a half, then the smallest and largest numbers written, for any count written" $
      sequence_
        [ do
            let order = numberOrder (writtenNumbers n)
            take 2 order `shouldBe` [0, 1 / 2]
            if n == 0
              then drop 2 order `shouldSatisfy` (not . null)
              else take (length (nub [1000, 1000 * n])) (drop 2 order) `shouldBe` nub [1000, fromIntegral (1000 * n)]
            -- every number written is in it, once
            writtenNumbers n `shouldSatisfy` all (`elem` order)
            length order `shouldBe` length (nub order)
        | n <- [0 .. 80] ]

    it "G5: takes the numbers written in an order whose every prefix is spread over their range" $
      sequence_
        [ do
            let w = writtenNumbers n
                order = drop 2 (numberOrder w)
            sequence_
              [ do
                  let taken = take p order
                      positions = sort [ length (takeWhile (/= x) w) | x <- taken ]
                      gap = maximum (zipWith (-) (drop 1 positions) positions)
                  gap `shouldSatisfy` (<= ceiling (2 * fromIntegral (n - 1) / fromIntegral (p - 1) :: Rational))
              | p <- [2 .. n] ]
        | n <- [2 .. 100] ]

    it "keeps zero, a half, a third and a seventh, and the whole numbers and halves beside each number written" $ do
      let order = numberOrder [0, 10]
      take 9 order `shouldBe` [0, 1 / 2, 10, -1 / 2, 1 / 3, -1 / 3, 1 / 7, -1 / 7, -1]
      drop 9 order `shouldBe` [1, 9, 11, 21 / 2, 19 / 2, 5]

    it "puts the largest of seventy numbers third, then the middle" $
      take 5 (numberOrder (writtenNumbers 70)) `shouldBe` [0, 1 / 2, 1000, 70000, 35000]

  -- The levels together: values built by the functions the binary calls, in the
  -- order it calls them: numbers, then the options of a choice in turn, then the
  -- fields of a record (at most 256 rows), then the inputs of an assertion (at
  -- most 64).
  describe "dateOrder" $ do
    let written = [(4, 7, 2027), (31, 12, 2025), (1, 3, 2026), (29, 2, 2028)]
    it "starts with a leap day and a day of the year 0, however many dates a rule writes" $
      sequence_
        [ take 2 (dateOrder (take n written)) `shouldBe` [(29, 2, 2000), (1, 1, 0)] | n <- [0 .. length written] ]

    it "holds every date the rule writes, and the day before and the day after each, across the ends of months and years" $ do
      let ds = dateOrder written
      forM_ written (`shouldSatisfy` (`elem` ds))
      -- 31 December and 1 January; 1 March and the last day of February
      forM_ [(30, 12, 2025), (1, 1, 2026), (28, 2, 2026), (2, 3, 2026), (3, 7, 2027), (5, 7, 2027), (28, 2, 2028), (1, 3, 2028)] (`shouldSatisfy` (`elem` ds))

    it "holds the days on either side of the ends of a leap year's February, another's, and 1900 and 2000, and years at or before zero" $ do
      let ds = dateOrder []
      forM_ [ (28, 2, 2024), (29, 2, 2024), (1, 3, 2024), (28, 2, 2023), (1, 3, 2023), (31, 12, 2023), (1, 1, 2024)
            , (28, 2, 1900), (1, 3, 1900), (29, 2, 2000), (1, 1, 0), (29, 2, 0), (31, 12, -1) ] (`shouldSatisfy` (`elem` ds))
      -- not a date: 29 February 1900 and 2023
      forM_ [(29, 2, 1900), (29, 2, 2023)] (`shouldSatisfy` (`notElem` ds))
      any (\(_, _, y) -> y <= 0) ds `shouldBe` True

    it "leaves out what is not a date, and every value it gives is one, once" $ do
      let ds = dateOrder [(30, 2, 2024), (0, 1, 2024), (1, 13, 2024), (31, 4, 2024), (15, 6, 2024)]
      length ds `shouldBe` length (nub ds)
      forM_ ds \(d, m, y) -> validDate d m y `shouldBe` True
      (15, 6, 2024) `elem` ds `shouldBe` True
      (30, 2, 2024) `elem` ds `shouldBe` False

    it "has the first and the last of the dates a rule writes before the rest, as numbers have" $ do
      let ds = dateOrder [ (1, 1, y) | y <- [1990 .. 2020] ]
          at d = length (takeWhile (/= d) ds)
      at (1, 1, 1990) < at (1, 1, 2005) `shouldBe` True
      at (1, 1, 2020) < at (1, 1, 2005) `shouldBe` True

  describe "validDate, previousDay and nextDay" $ do
    it "know the Gregorian calendar in any year, as the evaluator's dates do" $ do
      validDate 29 2 2024 `shouldBe` True
      validDate 29 2 1900 `shouldBe` False
      validDate 29 2 2000 `shouldBe` True
      validDate 29 2 0 `shouldBe` True
      validDate 29 2 (-4) `shouldBe` True
      validDate 29 2 (-1) `shouldBe` False
      validDate 31 4 2024 `shouldBe` False
      validDate 0 1 2024 `shouldBe` False
      validDate 1 13 2024 `shouldBe` False
      validDate 31 12 100000 `shouldBe` True

    it "step across the ends of months and years, and undo each other" $ do
      nextDay (31, 12, 1999) `shouldBe` (1, 1, 2000)
      nextDay (28, 2, 1900) `shouldBe` (1, 3, 1900)
      nextDay (28, 2, 2000) `shouldBe` (29, 2, 2000)
      nextDay (30, 4, 2024) `shouldBe` (1, 5, 2024)
      previousDay (1, 1, 2000) `shouldBe` (31, 12, 1999)
      previousDay (1, 3, 1900) `shouldBe` (28, 2, 1900)
      previousDay (1, 3, 2000) `shouldBe` (29, 2, 2000)
      previousDay (1, 1, 0) `shouldBe` (31, 12, -1)
      sequence_
        [ do
            validDate d' m' y' `shouldBe` True
            previousDay (nextDay (d, m, y)) `shouldBe` (d, m, y)
            nextDay (previousDay (d, m, y)) `shouldBe` (d, m, y)
        | y <- [-401, -4, -1, 0, 1, 4, 100, 400, 1899, 1900, 2000, 2023, 2024]
        , m <- [1 .. 12], d <- [1, 2, 27, 28, 29, 30, 31], validDate d m y
        , let (d', m', y') = nextDay (d, m, y) ]

  describe "the levels together" $ do
    let numbersV n = map Num (numberOrder (writtenNumbers n))
        optionVals name lists = [ Opt name row | row <- combineValues 256 lists ]
        recordVals lists = [ Rec row | row <- combineValues 256 lists ]
        choice = roundRobin
        optionOf (Opt o _) = o
        optionOf _ = ""
        -- a choice whose o-th option holds c numbers
        counted :: [Int] -> [V]
        counted counts = choice [ optionVals (show o) [map (Num . fromIntegral) [1 .. c]] | (o, c) <- zip [0 :: Int ..] counts ]

    it "G3: gives every option of a choice a value among its first values, and every factor of it each option" $
      sequence_
        [ do
            let list = counted counts
                options = map show [0 .. length counts - 1]
                k = reached (replicate m (length list))
            -- among the first c values, one of each option
            Set.fromList (map optionOf (take (length counts) list)) `shouldBe` Set.fromList options
            let pts = combineValues limit (replicate m list)
            sequence_
              [ Set.fromList [ optionOf (r !! j) | r <- pts ] `shouldSatisfy` (\seen -> all (`Set.member` seen) options)
              | j <- [0 .. m - 1], length counts <= k ]
            -- two factors of one choice: the same option at one row, different options at another
            sequence_
              [ do
                  any (\r -> optionOf (r !! j) == optionOf (r !! j')) pts `shouldBe` True
                  any (\r -> optionOf (r !! j) /= optionOf (r !! j')) pts `shouldBe` True
              | j <- [0 .. m - 1], j' <- [j + 1 .. m - 1] ]
        | m <- [1 .. 7]
        , counts <- [[1, 1], [1, 5], [3, 3], [30, 30], [1, 1, 1], [4, 30, 2], [9, 9, 9, 9, 9], [40, 1], [12, 12, 12, 12, 12, 12, 12, 12]] ]

    it "G3, G4: meets every option, up to q of them, with each of the first q numbers of a number beside it" $
      sequence_
        [ do
            let list = counted counts
                numbers = numbersV nn
                m = 1 + others
                q = pairModulus m
                pts = combineValues limit (list : replicate others numbers)
            sequence_
              [ [ (optionOf o, x) | o <- take q list, x <- take q numbers ]
                  `shouldSatisfy` all (\(o, x) -> any (\r -> optionOf (r !! 0) == o && r !! (1 + other) == x) pts)
              | other <- [0 .. others - 1] ]
        | others <- [1 .. 4], nn <- [0, 1, 3, 20, 55, 80]
        , counts <- [[1, 1], [2, 2], [3, 9], [30, 30], [1, 1, 1], [1, 20], [20, 1]] ]

    it "a record as one of two inputs: its two number fields are equal at some points and different at others, and reach the ends of the range" $
      sequence_
        [ do
            let numbers = numbersV nn
                records = recordVals [numbers, numbers]
                pts = combineValues limit [records, numbers]
                field f = [ r !! f | Rec r : _ <- pts ]
            any (uncurry (==)) [ (a, b) | Rec [a, b] : _ <- pts ] `shouldBe` True
            any (uncurry (/=)) [ (a, b) | Rec [a, b] : _ <- pts ] `shouldBe` True
            let ends = [Num 0, Num (1 / 2)] <> (if nn == 0 then [] else [Num 1000, Num (fromIntegral (1000 * nn))])
            sequence_ [ ends `shouldSatisfy` all (`elem` field f) | f <- [0, 1] ]
        | nn <- [0, 1, 2, 5, 20, 30, 56, 80] ]

    it "a nullary option beside an option that holds a number: each option meets the first q numbers of another input" $
      sequence_
        [ do
            let numbers = numbersV nn
                list = choice [ [Opt "red" []], optionVals "num" [numbers] ]
                pts = combineValues limit [list, numbers]
                q = pairModulus 2
            [ (optionOf o, x) | o <- take q list, x <- take q numbers ]
              `shouldSatisfy` all (\(o, x) -> any (\r -> optionOf (r !! 0) == o && r !! 1 == x) pts)
        | nn <- [0, 1, 4, 30, 60] ]

    it "a three-value enum beside a list of numbers of even or odd length: each value meets each of the first three numbers" $
      sequence_
        [ do
            let numbers = numbersV nn
                enum = [ Opt "red" [], Opt "green" [], Opt "blue" [] ]
                pts = combineValues limit [enum, numbers]
            [ (e, x) | e <- enum, x <- take 3 numbers ]
              `shouldSatisfy` all (\(e, x) -> any (== [e, x]) pts)
        | nn <- [0 .. 80] ]

    it "more than q options: every option has a value among the first values of its list, which is all it is promised" $
      sequence_
        [ do
            let list = counted (replicate c 8)
                pts = combineValues limit [list]
            Set.fromList [ optionOf a | [a] <- pts ] `shouldBe` Set.fromList (map show [0 .. c - 1])
        | c <- [4, 5, 7, 8, 16, 40, 64] ]

    it "two choices in one record, as the only input: the same option and different options, each pair of options" $
      sequence_
        [ do
            let numbers = numbersV nn
                pick = choice [ optionVals "Alpha" [numbers], optionVals "Beta" [numbers] ]
                records = recordVals [pick, pick]
                pts = combineValues limit [records]
                seen = Set.fromList [ (optionOf a, optionOf b) | [Rec [a, b]] <- pts ]
            seen `shouldBe` Set.fromList [ (a, b) | a <- ["Alpha", "Beta"], b <- ["Alpha", "Beta"] ]
        | nn <- [0, 1, 2, 5, 18, 30, 80] ]

    it "a choice and a number in one record, as the only input: each option with each of the first q numbers" $
      sequence_
        [ do
            let numbers = numbersV nn
                pick = choice [ optionVals "Alpha" [numbers], optionVals "Beta" [numbers] ]
                records = recordVals [pick, numbers]
                pts = combineValues limit [records]
                seen = Set.fromList [ (optionOf a, b) | [Rec [a, b]] <- pts ]
            [ (o, x) | o <- ["Alpha", "Beta"], x <- take 3 numbers ] `shouldSatisfy` all (`Set.member` seen)
        | nn <- [0, 1, 2, 5, 18, 30, 80] ]

    it "two number fields of one record, as the only input, are equal at some points and different at others, with any number written" $
      sequence_
        [ do
            let numbers = numbersV nn
                pts = combineValues limit [recordVals [numbers, numbers]]
            any (uncurry (==)) [ (a, b) | [Rec [a, b]] <- pts ] `shouldBe` True
            any (uncurry (/=)) [ (a, b) | [Rec [a, b]] <- pts ] `shouldBe` True
        | nn <- [0 .. 80] ]

    it "takes the options in turn at every level, so a choice held by an option of a choice has both of the outer options first" $ do
      let inner = counted [1, 1, 1]
          outer = choice [ optionVals "x" [inner], optionVals "y" [inner] ]
      map optionOf (take 2 outer) `shouldBe` ["x", "y"]

-- | A value, of whatever the factor holds: a number, an option of a choice with
-- the values of its fields, or a record with those of its fields.
data V = Num Rational | Opt String [V] | Rec [V]
  deriving (Eq, Ord, Show)

pairsOf :: [[Int]] -> Int -> Int -> Set.Set (Int, Int)
pairsOf rs j j' = Set.fromList [ (r !! j, r !! j') | r <- rs ]
