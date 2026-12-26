{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE OverloadedRecordDot #-}

-- | Files whose check used to take a time that multiplied with each line or term
-- (legalese/l4-ide#1254, #1346).
--
-- The search went on from outcomes that had already failed (Note [A path that has
-- failed] in "L4.TypeCheck.Types"), and checked an operand once for each meaning
-- of the operator above it, whether or not the operand can come out as what that
-- meaning takes ('L4.TypeCheck.appCandidateFilter'). The sums with an error in
-- them are in "VariadicRescueScaleSpec".
module SearchScaleSpec (spec) where

import Control.Exception (evaluate)
import Data.Text (Text)
import qualified Data.Text as Text
import System.Mem (getAllocationCounter)
import Test.Hspec

import L4.API.VirtualFS (checkWithImports, emptyVFS)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.TypeCheck.Types (Severity (..), severity)

spec :: Spec
spec = describe "a file is checked in time that does not multiply with its length" $ do
  -- Counted in the bytes this thread allocates, as the ratio between two sizes, one
  -- twice the other. Linear cost gives a ratio near 2, and the cost of each of
  -- these used to double, at least, with each step: 256 at 8 and 16.
  mapM_ (scales (const 0))
    [ ("names with no type, used above the lines that define them, with an operator of the file's own", names recordMinuses, 8)
    , ("the same with daydate imported", names daydate, 8)
    , ("one long difference, with an operator of the file's own", difference recordMinus, 8)
    , ("the same with daydate imported", difference daydate, 8)
    , ("a long difference in both branches of an IF, with daydate imported", inBranches, 8)
    , ("the conditions a constructor collects into its list, with later sections that bind the same names", collected, 4)
    ]
  -- each of the uses is reported, once
  scales id ("obligations nested by HENCE, with a name in each act that has two meanings", obligations, 6)

-- | @scales errors (label, source, size)@: @source k@ is reported with @errors k@
-- errors.
scales :: (Int -> Int) -> (String, Int -> Text, Int) -> Spec
scales errors (label, source, size) = it label $ do
  let allocated k = do
        src <- evaluate (source k)
        _ <- evaluate (Text.length src)
        a0 <- getAllocationCounter
        errs <- case checkWithImports emptyVFS src of
          Left es -> fail ("the module failed to check: " <> show es)
          Right r -> evaluate (length [ () | e <- r.tcdErrors, severity e == SError ])
        a1 <- getAllocationCounter
        errs `shouldBe` errors k
        pure (fromIntegral (a0 - a1) :: Double)
  -- Whatever the first check of a module computes once, it computes here.
  _ <- allocated 2
  small <- allocated size
  large <- allocated (2 * size)
  large / small `shouldSatisfy` (< 8)

daydate, recordMinus, recordMinuses :: [Text]
daydate = ["IMPORT daydate", ""]
recordMinus =
  [ "DECLARE r1 HAS n1 IS A NUMBER"
  , "GIVEN x IS A r1, y IS A NUMBER", "GIVETH A r1", "`__MINUS__` x y MEANS x", "" ]
recordMinuses = recordMinus <>
  [ "GIVEN x IS A r1, y IS A r1", "GIVETH A NUMBER", "`__MINUS__` x y MEANS 0", ""
  , "GIVEN x IS A NUMBER, y IS A r1", "GIVETH A r1", "`__MINUS__` x y MEANS y", "" ]

sumOf :: [Text] -> [Text] -> Text
sumOf defs body = Text.unlines $
  defs <> [ "GIVEN a IS A NUMBER, b IS A NUMBER", "GIVETH A NUMBER" ] <> body

-- | @v4 MEANS a MINUS v2 MINUS v3@, and so on down to @v1@.
names :: [Text] -> Int -> Text
names defs k = sumOf defs $
  [ "`the last sum` MEANS " <> v k, "    WHERE" ]
  <> [ "        " <> v i <> " MEANS a MINUS " <> v (i - 2) <> " MINUS " <> v (i - 1) | i <- [k, k - 1 .. 3] ]
  <> [ "        v2 MEANS a MINUS v1", "        v1 MEANS a MINUS b" ]
  where
    v i = "v" <> Text.pack (show i)

-- | @a MINUS b MINUS b ...@
difference :: [Text] -> Int -> Text
difference defs k = sumOf defs [ "`the last sum` MEANS " <> minuses k ]

minuses :: Int -> Text
minuses k = Text.intercalate " MINUS " ("a" : replicate (k - 1) "b")

inBranches :: Int -> Text
inBranches k = sumOf daydate [ "`the last sum` MEANS " <> foldr nest "a" [1 .. k] ]
  where
    nest _ acc = "((IF a > b THEN " <> acc <> " ELSE b) MINUS b)"

collected :: Int -> Text
collected k = Text.unlines $
  [ "DECLARE Bag HAS items IS A LIST OF BOOLEAN", "", "§ `Part 1`", "    GIVEN a IS A NUMBER, b IS A NUMBER", ""
  , "GIVETH A Bag"
  , "`the bag` MEANS Bag OF " <> Text.intercalate ", " (take k (cycle ["(a AT LEAST 0)", "(a AT MOST b)", "(b AT LEAST 1)"])) ]
  <> concat [ ["", "§ `Part " <> Text.pack (show n) <> "`", "    GIVEN a IS A NUMBER, b IS A NUMBER"] | n <- [2 .. 5 :: Int] ]

obligations :: Int -> Text
obligations k = Text.unlines $
  [ "DECLARE Actor IS ONE OF P", "DECLARE Act IS ONE OF pay HAS n IS A NUMBER", "", "`d` MEANS 30", "`d` MEANS 31", ""
  , "GIVETH A DEONTIC Actor Act", "`the chain` MEANS" ]
  <> concat [ [ indent i <> "PARTY P MUST pay d WITHIN 30", indent i <> "HENCE" ] | i <- [1 .. k] ]
  <> [ indent (k + 1) <> "FULFILLED" ]
  where
    indent i = Text.replicate (2 * i) " "
