{-# LANGUAGE OverloadedStrings #-}

-- | What a chain of @=@ on inputs with no stated type costs to check, beside the
-- prelude, which gives sets an @=@ too (legalese/l4-ide#1526).
--
-- Each @=@ is a fork of the built-in meaning and the set one. Where an input
-- turns out to be a number only at the end of the rule, the outcomes that bind
-- alike have to be run as one ('L4.TypeCheck.Types.mergeAlike'). Keeping them
-- apart by the number of set meanings each took doubled the cost at every
-- conjunct: @l4 check@ of 16 inputs allocated 14 GB, against 0.8 GB with the fault mended.
module BuiltinBesideScaleSpec (spec) where

import Data.Text (Text)
import qualified Data.Text as Text
import Data.Traversable (for)
import System.Mem (getAllocationCounter)
import System.Timeout (timeout)
import Test.Hspec

import OverloadScaleSpec (errorsIn, watchdogSeconds)

spec :: Spec
spec = describe "a chain of = on inputs with no stated type" $
  -- Counted in the bytes this thread allocates, which nothing else running
  -- changes, and compared with the chain of 8. Measured on the commit before
  -- the set meanings were read this way (17.7, 33, 53 and 78 MB for 8, 12, 16
  -- and 20 inputs): 1.9, 3.0 and 4.4 times the chain of 8. The bound of 8
  -- leaves room above 4.4, and a cost that doubles with each conjunct is at
  -- least 16 times at 12 inputs.
  it "allocates less than 8 times as much for 12, 16 and 20 inputs as for 8" $ do
    let allocated n = do
          let src = chain n
          a0 <- getAllocationCounter
          r <- timeout (watchdogSeconds * 1000000) (errorsIn src)
          a1 <- getAllocationCounter
          r `shouldBe` Just 0
          pure (fromIntegral (a0 - a1) :: Double)
    -- Whatever the first check computes once, it computes here.
    _ <- allocated 2
    base <- allocated 8
    ratios <- for [12, 16, 20] $ \ n -> (n,) . (/ base) <$> allocated n
    ratios `shouldSatisfy` all ((< 8) . snd)

-- | @x1 = x2 AND .. AND x(n-1) = xn AND x1 + 1 > 0@ over @n@ unstated inputs.
chain :: Int -> Text
chain n =
  Text.unlines
    [ "IMPORT prelude"
    , ""
    , "`all same` MEANS"
    , "  GIVEN " <> Text.intercalate ", " xs
    , "  YIELD " <> Text.intercalate " AND " (zipWith equals xs (drop 1 xs) <> ["x1 + 1 > 0"])
    ]
  where
    xs = [ "x" <> Text.pack (show i) | i <- [1 .. n] ]
    equals a b = a <> " EQUALS " <> b
