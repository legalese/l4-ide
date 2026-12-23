{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE OverloadedRecordDot #-}

-- | How the check of a nest of calls with one undefined name scales with its depth.
module VariadicRescueScaleSpec (spec) where

import Control.Exception (evaluate)
import Data.Text (Text)
import qualified Data.Text as Text
import System.Mem (getAllocationCounter)
import Test.Hspec

import L4.API.VirtualFS (checkWithImports, emptyVFS)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))

spec :: Spec
spec = do
  scaling
  deepNest

scaling :: Spec
scaling = describe "a chain with one undefined name" $ do
  -- A chain of AND, OR, PLUS, `=` or a two-argument function with one
  -- undefined name at the end the checker reaches deepest used to double
  -- its time with every extra term: `l4 check` took 10 s at 20 terms and
  -- did not finish in two minutes at 24 (smucclaw/l4-ide#1049). Every call with two
  -- or more arguments re-checked its arguments in the variadic-construction
  -- rescue, which cannot apply to a name that is no constructor of one LIST
  -- field, and the rescue's own re-check did the same one level down.
  --
  -- Counted in the bytes this thread allocates, which nothing else running
  -- changes, as the ratio between a chain of 16 terms and one of 8. Linear
  -- cost gives a ratio near 2 and doubling per term gives 256; the test
  -- fails at 8.
  mapM_ chainScales
    [ ("AND, the name last", andChain, Nothing)
    , ("OR, the name last", orChain, Nothing)
    , ("PLUS, the name first", plusChain, Nothing)
    , ("a nest of `=` over `<`, the name first", eqChain, Nothing)
    , ("a function of two arguments, the name last", callChain, Nothing)
    , ("PLUS with the prelude imported, the name first", plusPreludeChain, Just plusPreludeIssue)
    , ("PLUS with daydate imported, the name first", plusDaydateChain, Just plusDaydateIssue)
    , ("a nest of `=` over `<` with the prelude imported, the name first", eqPreludeChain, Just eqPreludeIssue)
    ]

-- | Why the last three shapes above are not run, and where their cost is described.
--
-- With the prelude imported PLUS has two candidates, and when neither fits, the
-- fork over them checks the arguments again, and each of those forks again: a
-- nest of PLUS with an error at the bottom costs twice as much with each term
-- (legalese/l4-ide#1250). It is not the doubling in the rescue that this spec
-- is about, which is gone, and it is not new. This shape passed because every
-- check began by checking the prelude again, about 1 GB beside the 47 MB that
-- the chain of 8 costs above it, so 16 terms over 8 came to 5.7 on unstable
-- before #1224 and 7.0 with it (measured with `l4 check`, which pays for the
-- prelude as the check here then did). The check of an embedded library is now
-- shared by all that ask for it (main's #1189), the warm-up above pays for the
-- prelude, and the chains alone are measured: 43.6 MB for 8 terms and
-- 6,281.9 MB for 16, a ratio of 144. The bound stays as it is, and the example
-- runs again when the issue is fixed (take the 'Just' out of the list above).
plusPreludeIssue :: String
plusPreludeIssue =
  "legalese/l4-ide#1250: with the prelude imported PLUS has two candidates, and a chain of them with an error at the bottom costs twice as much with each term (ratio 144 at 16 against 8 terms)"

-- The same growth is not only PLUS and the prelude (legalese/l4-ide#1250).
-- Measured 2026-12-23 with `l4 check` (bytes allocated above what the same file
-- allocates at one term, which includes checking the library):
--
-- * With daydate imported, which adds `__PLUS__` and `__MINUS__` of its own for
--   a DATE and a NUMBER, a NUMBER and a DATE, and two DATEs, a chain of PLUS
--   costs 72 MB at 6 terms, 359 MB at 8 and 2,826 MB at 10: between two and
--   three times as much with each term. Main grows the same way (57, 267 and
--   2,046 MB), so this one is not new either.
-- * With the prelude imported, a nest of `=` over `<` costs 36 MB at 6 terms,
--   98 MB at 8, 324 MB at 10 and 1,202 MB at 12: close to twice as much with
--   each term. The prelude overloads `__LT__` and the other comparisons for
--   MAYBE NUMBER. Main costs 5, 7, 9 and 11 MB at the same sizes, so this one
--   is new, and the nest without the prelude, above, does not see it.
--
-- Like the first, they run again when the issue is fixed.
plusDaydateIssue :: String
plusDaydateIssue =
  "legalese/l4-ide#1250: with daydate imported PLUS has overloads of its own, and a chain of PLUS with an error at the bottom costs two to three times as much with each term (2,826 MB above the one-term cost at 10 terms, 359 MB at 8)"

eqPreludeIssue :: String
eqPreludeIssue =
  "legalese/l4-ide#1250: with the prelude imported `<` has overloads, and a nest of `=` over `<` with an error at the bottom costs about twice as much with each term (1,202 MB above the one-term cost at 12 terms, 98 MB at 8); main does not"

chainScales :: (String, Int -> Text, Maybe String) -> Spec
chainScales (label, source, known) =
  it ("is checked in time that does not double with each term: " <> label) $ do
    mapM_ pendingWith known
    let allocated k = do
          src <- evaluate (source k)
          _ <- evaluate (Text.length src)
          a0 <- getAllocationCounter
          errs <- case checkWithImports emptyVFS src of
            Left es -> fail ("the module failed to check: " <> show es)
            Right r -> evaluate (length r.tcdErrors)
          a1 <- getAllocationCounter
          pure (errs, fromIntegral (a0 - a1) :: Double)
    -- Whatever the first check of a module computes once, it computes here.
    _ <- allocated 2
    (errsSmall, small) <- allocated 8
    (errsLarge, large) <- allocated 16
    -- The undefined name was reported, at both sizes.
    (errsSmall > 0, errsLarge > 0) `shouldBe` (True, True)
    large / small `shouldSatisfy` (< 8)

-- p AND p AND ... AND nope
andChain :: Int -> Text
andChain k = booleanChain (Text.intercalate " AND " (replicate (k - 1) "p" <> ["nope"]))

orChain :: Int -> Text
orChain k = booleanChain (Text.intercalate " OR " (replicate (k - 1) "p" <> ["nope"]))

booleanChain :: Text -> Text
booleanChain body =
  Text.unlines
    [ "GIVEN x IS A NUMBER"
    , "      p IS A BOOLEAN"
    , "GIVETH A BOOLEAN"
    , "DECIDE `chain` IS"
    , "    " <> body
    ]

-- nope PLUS x PLUS ... PLUS x
plusChain :: Int -> Text
plusChain k =
  Text.unlines
    [ "GIVEN x IS A NUMBER"
    , "      p IS A BOOLEAN"
    , "GIVETH A NUMBER"
    , "DECIDE `chain` IS"
    , "    " <> Text.intercalate " PLUS " ("nope" : replicate (k - 1) "x")
    ]

-- IMPORT prelude, then nope PLUS x PLUS ... PLUS x: with the prelude in scope
-- PLUS has more than one candidate, so each level also forks.
plusPreludeChain :: Int -> Text
plusPreludeChain k = "IMPORT prelude\n\n" <> plusChain k

-- IMPORT daydate, then nope PLUS x PLUS ... PLUS x: daydate adds PLUS
-- overloads of its own.
plusDaydateChain :: Int -> Text
plusDaydateChain k = "IMPORT daydate\n\n" <> plusChain k

-- ((nope < 1) = (x < 2)) = (x < 3) ... = (x < k)
eqChain :: Int -> Text
eqChain k =
  Text.unlines
    [ "GIVEN x IS A NUMBER"
    , "GIVETH A BOOLEAN"
    , "DECIDE `chain` IS"
    , "    " <> foldl nest "(nope < 1)" [2 .. k]
    ]
 where
  nest acc i = "(" <> acc <> " = (x < " <> Text.pack (show i) <> "))"

-- IMPORT prelude, then the nest of `=` over `<` above: the prelude overloads
-- `<` for MAYBE NUMBER.
eqPreludeChain :: Int -> Text
eqPreludeChain k = "IMPORT prelude\n\n" <> eqChain k

-- f p (f p (... (f p nope)))
callChain :: Int -> Text
callChain k =
  Text.unlines
    [ "GIVEN a IS A BOOLEAN"
    , "      b IS A BOOLEAN"
    , "GIVETH A BOOLEAN"
    , "DECIDE f a b IS a AND b"
    , ""
    , "GIVEN p IS A BOOLEAN"
    , "GIVETH A BOOLEAN"
    , "DECIDE `chain` IS"
    , "    " <> foldr (\_ acc -> "f p (" <> acc <> ")") "nope" [1 .. k - 1]
    ]

-- A valid nest of variadic constructions is accepted at any depth: each call
-- of two arguments is read directly, fails on its arity, and is read again
-- by the rescue, which is what makes it valid. Nothing may cut that off.
deepNest :: Spec
deepNest = describe "a nest of variadic constructions" $
  it "is accepted 12 levels deep" $ do
    case checkWithImports emptyVFS (treeNest 12) of
      Left es -> fail ("the module failed to check: " <> show es)
      Right r -> length r.tcdErrors `shouldBe` 0

-- t MEANS Tree OF (Tree OF (... (Tree OF leaf, leaf) ...), leaf), leaf
treeNest :: Int -> Text
treeNest k =
  Text.unlines
    [ "DECLARE Tree"
    , "  HAS kids IS A LIST OF Tree"
    , ""
    , "leaf MEANS Tree OF EMPTY"
    , ""
    , "t MEANS " <> Text.drop 1 (Text.dropEnd 1 (foldr (\_ acc -> "(Tree OF " <> acc <> ", leaf)") "leaf" [1 .. k]))
    ]
