{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE OverloadedRecordDot #-}

-- | What the passes over JSONDECODE cost a module that has none
-- (smucclaw/l4-ide#1078).
module JsonDecodeCostSpec (spec) where

import Control.DeepSeq (force)
import Control.Exception (evaluate)
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Optics
import System.Mem (getAllocationCounter)
import Test.Hspec

import L4.API.VirtualFS (checkWithImports, emptyVFS)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.Syntax (Expr, Module, Resolved, cosmosExpr)
import L4.TypeCheck (decodesAtTypeParameters, decodesWithoutType, moduleTypeParameters, zonkDecodeTargets)

spec :: Spec
spec = describe "the passes over JSONDECODE" $ do
  -- They run on every module checked, the prelude included, so a module with
  -- no JSONDECODE must pay next to nothing for them: each first asks whether
  -- the module mentions JSONDECODE at all, from its names alone
  -- ('L4.TypeCheck.mentionsJsonDecode'). While they found their nodes by
  -- walking every expression, ledger requests in jl4-service-test went over
  -- the ledger's limit of 8192 MB.
  --
  -- Counted in the bytes this thread allocates, which nothing else running
  -- changes, as a share of what checking the same module allocates. Not
  -- against a walk of its own: what one walk costs depends on how GHC
  -- compiles it, and the same walk was measured at 41 MB and at 561 MB on the
  -- prelude in different builds. The zonk builds its result lazily, so the
  -- result is forced in full: unforced, only its first constructor would be
  -- counted, and a pass that rebuilt every expression would still look free.
  -- Forcing a module costs 0.1% of checking it by itself. Measured on the
  -- change that added the second pass: 0.3%. Measured 2026-12-23: 5.7 MB of
  -- the 1,444.6 MB that checking allocates, 0.39%, the same 5.7 MB as before
  -- the change to 'gplate' described under the control, beside a check that
  -- allocates 1,729.2 MB there. The limit is 0.5%: over the passes' own
  -- 0.39%, and under what they cost with one more walk over every expression,
  -- 1.19% by the figures the control measured and 0.60% by an earlier figure
  -- that was not reproduced, so that passes that walked again fail this test.
  -- It was 1%, which one walk passes at 1.19% and not at 0.60% (0.39% and 0.20%
  -- make 0.60%).
  it "cost a module with none under 0.5% of checking it" $ do
    (checkCost, r, m) <- checkedModule (manyRules 400)
    passCost <- allocated (passes r m)
    passCost / checkCost `shouldSatisfy` (< passLimit)

  -- The control: on the same module, the passes and one walk over every
  -- expression more (the cheapest way the passes have found their nodes) are
  -- over the limit above, so that passes that walked again would fail the test
  -- above. A walk alone was over the limit when this was written: 2.0%. What
  -- one walk costs depends on the build, as above. Measured 2026-12-23 on
  -- x86_64 Linux with GHC 9.10.3: the check 1,444.6 MB, the passes 5.7 MB
  -- (0.39%), one walk 11.45 MB (0.79%), the passes and the walk 17.1 MB, 1.19%.
  -- A walk over expressions no longer goes through the type, the names and the
  -- tokens in each node's annotation ('Optics.gplate' stops at an annotation:
  -- main's 67400defb9, #1190, which this tree has). An earlier figure for the
  -- same walk, from a build that is not recorded, was 2.95 MB with that change
  -- (0.20% of the check, 0.60% with the passes) and 65.3 MB without it (3.8%).
  -- The 2.95 MB was looked for on 2026-12-23 and not found again; the 65.3 MB
  -- and the 1,729.2 MB above were not rerun. At 0.5% the passes with a walk
  -- are over the limit by either figure, and the passes alone, at 0.39%, are
  -- not, with 0.11 points of headroom. CI builds with GHC 9.10.2, and no
  -- figure here is known to come from it: its runs of this suite on unstable
  -- showed only that the passes were under 1% and a walk over 1%, before
  -- 67400defb9, so the first run there of this code is the first with this
  -- limit. The test adds a walk to the passes and checks that the sum
  -- is over the limit, so that a limit that no longer sees a walk is found
  -- here. What shows that the limit still sees the passes' own work is the
  -- second control.
  it "would be over it with one more walk over every expression (the control)" $ do
    (checkCost, r, m) <- checkedModule (manyRules 400)
    passCost <- allocated (passes r m)
    walkCost <- allocated (evaluate (length (Optics.toListOf (Optics.gplate @(Expr Resolved) Optics.% cosmosExpr) m)))
    (passCost + walkCost) / checkCost `shouldSatisfy` (> passLimit)

  -- A module that has one pays little more: the passes walk only the parts of
  -- it that name JSONDECODE, and collect only the type parameters its types
  -- mention ('L4.TypeCheck.modulePieces'). While they walked the whole module
  -- instead, checking these rules with one JSONDECODE more allocated 21% more
  -- than checking them with none, and the passes cost 33% of it. Measured on
  -- the change that made them walk less: 0.4%.
  it "cost the same rules and one JSONDECODE more under 1% of checking it" $ do
    (checkCost, r, m) <- checkedModule (manyRules 400 <> oneDecode)
    passCost <- allocated (passes r m)
    passCost / checkCost `shouldSatisfy` (< 0.01)

  -- The second control: where every rule names JSONDECODE, the passes walk
  -- all of it, and are over the limit, so the two tests above see the
  -- passes' work. Measured: 12.4%; 43.5% (456.8 MB of 1,050.0 MB) before the
  -- change to 'gplate' under the first control, and 1.7% (12.6 MB of 734.6 MB)
  -- with it, which is over the limit by less than it was, because the passes'
  -- own walks stop at annotations too (measured 2026-12-23).
  it "are over it when every rule has one (the second control)" $ do
    (checkCost, r, m) <- checkedModule (manyDecodes 400)
    passCost <- allocated (passes r m)
    passCost / checkCost `shouldSatisfy` (> 0.01)

-- | The share of what checking a module allocates that the passes may cost
-- a module that has no JSONDECODE.
passLimit :: Double
passLimit = 0.005

-- | The passes over a checked module: the zonked module forced in full, and
-- the errors of the two that refuse a decode counted.
passes :: TypeCheckWithDepsResult -> Module Resolved -> IO Int
passes r m = do
  let subst = r.tcdSubstitution
      typeParams = moduleTypeParameters subst m
  _ <- evaluate (force (zonkDecodeTargets subst typeParams m))
  evaluate
    ( length (decodesAtTypeParameters subst typeParams m)
        + length (decodesWithoutType subst typeParams m)
    )

-- | What checking a module allocates, and the module it gives, forced
-- in full so that measuring a pass over it counts only the pass.
checkedModule :: Text -> IO (Double, TypeCheckWithDepsResult, Module Resolved)
checkedModule src = do
  -- Whatever the first check of a module computes once, it computes here.
  _ <- check (manyRules 1) >>= \ r -> evaluate (length r.tcdErrors)
  checkCost <- allocated (check src >>= \ r -> evaluate (length r.tcdErrors))
  r <- check src
  m <- evaluate (force r.tcdModule)
  pure (checkCost, r, m)

check :: Text -> IO TypeCheckWithDepsResult
check src = case checkWithImports emptyVFS src of
  Left errs -> fail ("the module failed to check: " <> show errs)
  Right r -> pure r

allocated :: IO a -> IO Double
allocated act = do
  a0 <- getAllocationCounter
  _ <- act
  a1 <- getAllocationCounter
  pure (fromIntegral (a0 - a1))

-- | @k@ rules with no JSONDECODE, each with a few expressions to walk.
manyRules :: Int -> Text
manyRules k = Text.unlines (concatMap rule [1 .. k])
  where
    rule i =
      let n = Text.pack (show i)
      in [ "GIVEN x IS A NUMBER"
         , "GIVETH A NUMBER"
         , "`rule " <> n <> "` x MEANS"
         , "  IF x > " <> n <> " THEN x * 2 + " <> n <> " ELSE x - " <> n
         , ""
         ]

-- | One rule that decodes JSON, at a type written down.
oneDecode :: Text
oneDecode = Text.unlines
  [ "GIVEN s IS A STRING"
  , "GIVETH AN EITHER STRING NUMBER"
  , "`decode it` s MEANS JSONDECODE s"
  ]

-- | @k@ rules that each decode JSON, at a type written down.
manyDecodes :: Int -> Text
manyDecodes k = Text.unlines (concatMap rule [1 .. k])
  where
    rule i =
      let n = Text.pack (show i)
      in [ "GIVEN s IS A STRING"
         , "GIVETH AN EITHER STRING NUMBER"
         , "`decode " <> n <> "` s MEANS JSONDECODE s"
         , ""
         ]
