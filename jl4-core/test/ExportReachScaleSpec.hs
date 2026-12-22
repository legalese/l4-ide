{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE OverloadedRecordDot #-}

-- | How the export check scales with the exports of a file and the rules they
-- call.
module ExportReachScaleSpec (spec) where

import Control.DeepSeq (force)
import Control.Exception (evaluate)
import Data.Text (Text)
import qualified Data.Text as Text
import System.Mem (getAllocationCounter)
import Test.Hspec

import L4.API.VirtualFS (checkWithImports, emptyVFS)
import L4.Export (checkExports)
import L4.Export.Shape (moduleDeclares, shapeEnvFromDeclares)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))

spec :: Spec
spec = describe "the export check over a chain of rules" $ do
  -- jl4-service refuses a deployment whose compile allocates more than
  -- @--max-compile-memory-mb@ (256 MB by default), and the language server
  -- runs the export check on every change. The check follows every rule that
  -- an @export calls, to find the ASSUMEs it reaches. It used to start that
  -- walk again for each @export, and to pay about half a megabyte to find the
  -- rules that one rule calls ('L4.Export.collectReachedUniques'), whatever the
  -- size of the rule: 40 exports over a chain of 60 one-line rules, with no
  -- ASSUME in sight, allocated 1,216 MB, and 1 export over the same chain 31 MB
  -- (before this change, 2026-12-11).
  --
  -- Counted in the bytes this thread allocates, which nothing else running
  -- changes, for the export check alone: the file is checked first, and its
  -- check result is forced before the count starts. Measured on the change that
  -- fixed both: 5.9 MB and 2.0 MB. With the walk shared and the dearer search of
  -- each rule, 40 exports cost 54 MB and 1 export 31 MB; with the cheaper search
  -- and a walk for each export, 49 MB and 2.0 MB. So the first bound fails if
  -- either is undone, and the second if the search is.
  it "reads the body of each rule once, however many exports call it" $ do
    -- Whatever the first check of a module computes once, it computes here.
    _ <- allocated (chain 1 5)
    (problems, bytes) <- allocated (chain 40 60)
    problems `shouldBe` 0
    bytes `shouldSatisfy` (< 25 * megabyte)

  it "pays little for each rule that an export calls" $ do
    _ <- allocated (chain 1 5)
    (problems, bytes) <- allocated (chain 1 60)
    problems `shouldBe` 0
    bytes `shouldSatisfy` (< 10 * megabyte)

  -- Each export reads the first of 30 ASSUMEs, and the check asks of each of
  -- the 30 whether the export reads it. Measured with the ASSUMEs found by one
  -- walk of each export's body: 7.2 MB, against 5.9 MB with no ASSUME at all.
  it "pays little for each ASSUME that an export does not read" $ do
    _ <- allocated (chainOf 1 1 5)
    (problems, bytes) <- allocated (chainOf 30 40 60)
    problems `shouldBe` 0
    bytes `shouldSatisfy` (< 15 * megabyte)

megabyte :: Int
megabyte = 1024 * 1024

-- | The export check of a file, with the bytes this thread allocates to make
-- it, and the number of problems it finds.
allocated :: Text -> IO (Int, Int)
allocated src = do
  _ <- evaluate (Text.length src)
  r <- case checkWithImports emptyVFS src of
    Left errs -> fail ("the module failed to check: " <> show errs)
    Right r -> evaluate r
  let env = shapeEnvFromDeclares (moduleDeclares r.tcdModule) r.tcdEntityInfo
  _ <- evaluate env
  a0 <- getAllocationCounter
  n <- length <$> evaluate (force (checkExports env [] r.tcdModule))
  a1 <- getAllocationCounter
  pure (n, fromIntegral (a0 - a1))

-- | @e@ exports, each of which calls a chain of @h@ one-line rules, each of
-- which calls the next, and none of which reads an ASSUME.
chain :: Int -> Int -> Text
chain = chainOf 0

-- | As 'chain', and with @a@ ASSUMEs, of which each export reads the first (no
-- ASSUME when @a@ is 0).
chainOf :: Int -> Int -> Int -> Text
chainOf a e h =
  Text.unlines $
    [ "ASSUME rate" <> tshow i <> " IS A NUMBER" | i <- [1 .. a] ] ++
    concat
      [ [ ""
        , "GIVEN n IS A NUMBER"
        , "GIVETH A NUMBER"
        , helper i <> " n MEANS " <> (if i < h then helper (i + 1) <> " n PLUS 1" else "n")
        ]
      | i <- [1 .. h]
      ]
      ++ concat
        [ [ ""
          , "@export Export " <> tshow j
          , "GIVEN n IS A NUMBER"
          , "GIVETH A NUMBER"
          , "`export " <> tshow j <> "` n MEANS " <> helper 1 <> " n PLUS " <> tshow j <> (if a > 0 then " PLUS rate1" else "")
          ]
        | j <- [1 .. e]
        ]
 where
  helper i = "`helper " <> tshow i <> "`"
  tshow = Text.pack . show
