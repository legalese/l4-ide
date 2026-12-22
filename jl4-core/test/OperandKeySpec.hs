{-# LANGUAGE OverloadedStrings #-}

-- | Two small pieces of the memo of applied RAND and ROR operands that no
-- contract can be made to show going wrong: the bucket an application is kept
-- in, and what a reset leaves of the memo.
module OperandKeySpec (spec) where

import qualified Data.IntMap.Strict as IntMap
import qualified Data.Map.Strict as Map
import System.Mem.StableName (makeStableName)
import Base (Uri (..), toNormalizedUri)
import Test.Hspec

import L4.EvaluateLazy.ContractFrame
import L4.EvaluateLazy.Machine (ContractMemo (..), appliedHash, clearedMemo, emptyContractMemo)
import L4.Evaluate.ValueLazy (Address (..))
import L4.Annotation (emptyAnno)
import L4.Syntax

spec :: Spec
spec = do
  -- The memo keeps applications in a bucket by hash and scans the bucket, so
  -- a hash that ignores something the key reads puts the applications that
  -- differ only in that into one bucket: a rule applied to ten thousand
  -- arguments at one clock scans ten thousand keys for each. The hash is
  -- equal for equal keys, so it cannot be tested by a verdict: it is tested
  -- here by what it tells apart.
  describe "the bucket of an applied operand" $ do
    let key syntax names clock events = MkAppliedKey syntax names clock events
        unique = MkUnique 'v' 1 uri
        events0 = KNoEvents
        at n = KNumber n
    it "differs when only the rule differs" $ do
      other <- syntaxFrom (1 :: Int, 2 :: Int, 3 :: Int)
      same <- syntaxFrom (4, 5, 6)
      appliedHash (key other [] (at 0) events0) `shouldNotBe` appliedHash (key same [] (at 0) events0)

    it "differs when only what a name denotes differs" $ do
      s <- syntaxFrom (1 :: Int, 2 :: Int, 3 :: Int)
      appliedHash (key s [(unique, at 1)] (at 0) events0)
        `shouldNotBe` appliedHash (key s [(unique, at 2)] (at 0) events0)

    it "differs when only the clock differs" $ do
      s <- syntaxFrom (1 :: Int, 2 :: Int, 3 :: Int)
      appliedHash (key s [] (at 1) events0) `shouldNotBe` appliedHash (key s [] (at 2) events0)

    it "differs when only the events differ" $ do
      s <- syntaxFrom (1 :: Int, 2 :: Int, 3 :: Int)
      let event i = KEvent (at 1) (at 2) (at 3) Nothing (MkAddress uri i)
      appliedHash (key s [] (at 0) (event 1)) `shouldNotBe` appliedHash (key s [] (at 0) (event 2))
      appliedHash (key s [] (at 0) events0) `shouldNotBe` appliedHash (key s [] (at 0) (event 1))

    it "is the same for equal keys" $ do
      s <- syntaxFrom (1 :: Int, 2 :: Int, 3 :: Int)
      appliedHash (key s [(unique, at 1)] (at 0) events0) `shouldBe` appliedHash (key s [(unique, at 1)] (at 0) events0)

  -- A key held by a frame across a reset must not meet a different shape that
  -- took its number afterwards, so a reset keeps the count. No evaluation
  -- resets in the middle of a directive today (the one caller that can is the
  -- TIMEZONE declaration, which comes before any directive), so this is pinned
  -- here, on the function the reset applies.
  describe "the memo after a reset" $
    it "keeps the number of shapes given, and drops what they were given to" $ do
      let used = emptyContractMemo
            { shapeCount = 7
            , shapes = Map.fromList [(MkShapeNode "x" [] [], 6)]
            , referenceKeys = Map.fromList [(MkAddress uri 1, KShape 6)]
            , applied = IntMap.fromList [(1, [])]
            }
          cleared = clearedMemo used
      cleared.shapeCount `shouldBe` 7
      Map.null cleared.shapes `shouldBe` True
      Map.null cleared.referenceKeys `shouldBe` True
      IntMap.null cleared.applied `shouldBe` True
  where
    uri = toNormalizedUri (Uri "file:///operand-key-spec")
    -- a rule's syntax made of objects that are distinct, so that their names are
    syntaxFrom :: (Int, Int, Int) -> IO RuleSyntax
    syntaxFrom (a, b, d) = do
      let expression n = Lit emptyAnno (NumericLit emptyAnno (fromIntegral n)) :: Expr Resolved
          action n = MkAction emptyAnno DMust (PatLit emptyAnno (NumericLit emptyAnno (fromIntegral n))) Nothing :: RAction Resolved
          name x = makeStableName $! x
      MkRuleSyntax <$> name (expression a) <*> name (action b) <*> name (Just (expression d))
        <*> name (expression (a + b + d)) <*> name (Just (expression (a * b * d + 1)))
