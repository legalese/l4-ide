-- | How much of an answer is read, and what says so when it was not all read
-- (legalese/l4-ide#1485, smucclaw/l4-ide#1005): 'cutOf' finds where an answer
-- stops short, the budget counts a list's cells apart from its levels, and
-- @JL4_MAX_LIST_CELLS@ takes only a whole number.
module ReadBudgetSpec (spec) where

import Data.Foldable (for_)
import Data.IORef (newIORef)
import qualified Data.Text as Text
import Test.Hspec

import L4.Evaluate.ReadBudget
import L4.Evaluate.ValueLazy (NF (..), Value (..))
import L4.EvaluateLazy.Exceptions (maximumStackSize)

number :: Rational -> NF
number = MkNF . ValNumber

-- | A list of the given cells, ending as given.
listOf :: [NF] -> NF -> NF
listOf cells end = foldr (\x rest -> MkNF (ValCons x rest)) end cells

spec :: Spec
spec = describe "ReadBudget" $ do
  describe "cutOf" $ do
    it "finds nothing in an answer that was read whole" $ do
      cutOf (number 1) `shouldBe` Nothing
      cutOf (listOf (map number [1 .. 500]) (MkNF ValNil)) `shouldBe` Nothing

    it "calls Omitted as the rest of a list the list length limit, and counts the elements before it" $ do
      cutOf (listOf (map number [1 .. 5]) Omitted) `shouldBe` Just (CutList 5)
      cutOf (listOf [] Omitted) `shouldBe` Just CutDepth

    it "calls Omitted anywhere else the nesting limit" $ do
      cutOf Omitted `shouldBe` Just CutDepth
      cutOf (listOf [number 1, Omitted, number 3] (MkNF ValNil)) `shouldBe` Just CutDepth
      cutOf (MkNF (ValConstructor undefinedName [number 1, Omitted])) `shouldBe` Just CutDepth

    it "reports the first stop, reading a cell's own value before the rest of the list" $ do
      cutOf (listOf [number 1, Omitted] Omitted) `shouldBe` Just CutDepth
      cutOf (listOf [number 1, number 2] Omitted) `shouldBe` Just (CutList 2)

    it "finds the stop of a list inside a list, and counts that list's own elements" $
      cutOf (listOf [listOf [number 1, number 2, number 3] Omitted] (MkNF ValNil)) `shouldBe` Just (CutList 3)

    it "reads a very long list without taking a level for each cell" $
      cutOf (listOf (replicate 250000 (number 1)) Omitted) `shouldBe` Just (CutList 250000)

  -- 'readChildren' is the rule for the pin, and 'L4.EvaluateLazy.nf' follows
  -- it part for part. These say what the rule is. That the evaluator reads
  -- what the rule says is for the examples that run a program (the CLI tests
  -- of @AnswerWhole@, with a limit of 100 to read, and the service tests).
  describe "the rule" $ do
    it "reads an endless list as far as its limit and no further, whatever the limit" $
      for_ [1, 2, 201, maximumListCells] $ \n ->
        (n, elementsRead (readBudget n)) `shouldBe` (n, n)

    it "does not read a cell that has no cells left, nor anything in it" $ do
      let spent = (readBudget 5) { cells = 0 }
      consRead spent `shouldBe` False
      map (exhausted . fst) (readChildren spent (ValCons () ())) `shouldBe` [True, True]

    it "reads a cell that has one cell left" $
      map (exhausted . fst) (readChildren ((readBudget 5) { cells = 1 }) (ValCons () ())) `shouldBe` [False, False]

    it "gives an element one level in and a list of its own the whole limit, wherever it lies in a list" $ do
      let b = readBudget 5
          deep = iterate nextCell b !! 3
          (elementBudget, tailBudget) = case map fst (readChildren deep (ValCons () ())) of
            [e, t] -> (e, t)
            other  -> error ("a cell has two parts, not " <> show (length other))
      elementBudget.levels `shouldBe` b.levels - 1
      elementBudget.cells `shouldBe` 5
      tailBudget.levels `shouldBe` b.levels
      tailBudget.cells `shouldBe` 1

    it "takes a level for each part of any other value" $
      map fst (readChildren wholeReadBudget (ValConstructor undefinedName [(), ()]))
        `shouldBe` replicate 2 (belowLevel wholeReadBudget)

    it "reads nesting to maximumStackSize levels and no deeper" $ do
      let go b n = if exhausted b then n else go (belowLevel b) (n + 1 :: Int)
      go wholeReadBudget 0 `shouldBe` maximumStackSize + 1

    it "reads 201 cells of a list for a reader that prints it, and shows 200 of them" $ do
      displayReadBudget.limit `shouldBe` maximumStackSize + 1
      elementsRead displayReadBudget `shouldBe` maximumStackSize

    it "works out the element of the last cell of a printed list, without a level to show it in" $ do
      let lastCell = iterate nextCell displayReadBudget !! maximumStackSize
      consRead lastCell `shouldBe` True
      map (exhausted . fst) (readChildren lastCell (ValCons () ())) `shouldBe` [True, False]
      consRead (nextCell lastCell) `shouldBe` False

    it "leaves the element of the last cell of an answer that is handed on as it is" $ do
      let lastCell = iterate nextCell wholeReadBudget !! (maximumListCells - 1)
      map (exhausted . fst) (readChildren lastCell (ValCons () ())) `shouldBe` [False, False]

  describe "the total of all the lists of one answer" $ do
    it "is a hundred times the limit of one list, and no more than a million" $ do
      totalListCells 100 `shouldBe` 10000
      totalListCells 9999 `shouldBe` 999900
      totalListCells 10000 `shouldBe` 1000000
      totalListCells 100000 `shouldBe` 1000000

    it "does not overflow for the largest limits an operator can set" $
      for_ [92233720368547759, 4611686018427387904, maxBound] $ \n ->
        (n, totalListCells n) `shouldBe` (n, 1000000)

    it "counts a cell against the total and says when it is one too many" $ do
      count <- newIORef 0
      let b = wholeReadBudget { tally = Just count }
      overs <- mapM (const (countCell b)) [1 .. totalListCells maximumListCells + 1]
      (or (init overs), last overs) `shouldBe` (False, True)

    it "counts nothing for a budget with no tally" $
      countCell wholeReadBudget `shouldReturn` False

    it "is named by the setting and the million" $ do
      tallyMessage wholeReadBudget `shouldSatisfy` Text.isInfixOf "JL4_MAX_LIST_CELLS"
      tallyMessage displayReadBudget `shouldSatisfy` Text.isInfixOf "1000000"

    it "is the ceiling for a reader that prints, whatever the list length limit says" $
      displayReadBudget.total `shouldBe` totalListCeiling

  describe "cutOfShown" $ do
    it "finds nothing in a list of 200 elements, which is all that is shown" $
      cutOfShown (listOf (map number [1 .. 200]) (MkNF ValNil)) `shouldBe` Nothing

    it "calls the 201st element, which is worked out and not shown, a cut at 200, whatever follows" $ do
      cutOfShown (listOf (map number [1 .. 200] ++ [Omitted]) (MkNF ValNil)) `shouldBe` Just (CutList 200)
      cutOfShown (listOf (map number [1 .. 200] ++ [Omitted]) Omitted) `shouldBe` Just (CutList 200)

    it "is cutOf for a depth that is cut before the 201st cell" $
      cutOfShown (listOf [number 1, Omitted] (MkNF ValNil)) `shouldBe` Just CutDepth

    it "is not what an answer that is handed on is read by, which has no hidden element" $
      cutOf (listOf (map number [1 .. 200] ++ [Omitted]) (MkNF ValNil)) `shouldBe` Just CutDepth

  describe "the limit's wording" $ do
    it "names the limit that stopped the answer" $ do
      cutMessage CutDepth `shouldSatisfy` Text.isInfixOf "the nesting limit"
      cutMessage (CutList maximumListCells) `shouldSatisfy` Text.isInfixOf "JL4_MAX_LIST_CELLS"
      cutMessage (CutList maximumListCells) `shouldSatisfy` Text.isInfixOf (Text.pack (show maximumListCells))

    it "says the number of elements that were read, and does not call it the setting when it is not" $ do
      cutMessage (CutList 201) `shouldSatisfy` Text.isInfixOf "more than 201 elements"
      cutMessage (CutList 201) `shouldSatisfy` (not . Text.isInfixOf "JL4_MAX_LIST_CELLS")

  describe "JL4_MAX_LIST_CELLS" $ do
    it "takes a whole number from 1 to the largest Int" $ do
      parseWholeNumber "1" `shouldBe` Just 1
      parseWholeNumber "100000" `shouldBe` Just 100000
      parseWholeNumber (show (maxBound :: Int)) `shouldBe` Just maxBound

    it "treats anything else as unset" $
      for_ ["0", "-5", "abc", "", "0300", "+300", "0x12C", " 300", "300\n", "(300)", "9223372036854775808", "18446744073709551617"] $ \v ->
        (v, parseWholeNumber v) `shouldBe` (v, Nothing)

-- | A constructor's name is never looked at by these tests.
undefinedName :: a
undefinedName = error "a constructor's name is not read by ReadBudgetSpec"

-- | How many elements of an endless list the rule reads: it follows the list's
-- rest, 'nextCell' by 'nextCell', as long as the cell is read and its element
-- has a level.
elementsRead :: ReadBudget -> Int
elementsRead = go 0
  where
    go n b = case map fst (readChildren b (ValCons () ())) of
      [e, t] | not (exhausted e) -> go (n + 1) t
      _                          -> n
