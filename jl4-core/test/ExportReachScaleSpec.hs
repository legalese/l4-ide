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

import L4.API.VirtualFS (checkWithImports, vfsFromList)
import L4.Export (checkExports, validateExportInputs)
import L4.Export.Shape (moduleDeclares, shapeEnvFromDeclares)
import L4.Import.Resolution (ResolvedImport (..), TypeCheckWithDepsResult (..))
import L4.TypeCheck.Types (CheckResult (..))

spec :: Spec
spec = describe "the export check over a chain of rules" $ do
  -- jl4-service refuses a deployment whose compile allocates more than
  -- @--max-compile-memory-mb@ (256 MB by default), and the language server
  -- runs the export check on every change. The check follows every rule that
  -- an @export calls, to find the ASSUMEs of imported modules it reaches, and
  -- the ASSUMEs of the file that it reads. It used to start that walk again for
  -- each @export, and to pay about half a megabyte to find the rules that one
  -- rule calls ('L4.Export.collectReachedUniques'), whatever the size of the
  -- rule: 40 exports over a chain of 60 one-line rules, with no ASSUME in
  -- sight, allocated 1,216 MB, and 1 export over the same chain 31 MB (before
  -- this change, 2026-12-11).
  --
  -- Counted in the bytes this thread allocates, which nothing else running
  -- changes, for the export check alone: the file is checked first, and its
  -- check result is forced before the count starts. Measured on the change that
  -- fixed both: 5.9 MB and 2.0 MB. With the walk shared and the dearer search of
  -- each rule, 40 exports cost 54 MB and 1 export 31 MB; with the cheaper search
  -- and a walk for each export, 49 MB and 2.0 MB. So the first bound fails if
  -- either is undone, and the second if the search is.
  --
  -- The module that these two files import declares one ASSUME that no export
  -- reads. With no ASSUME to find, the check follows no rule, and would measure
  -- nothing.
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

  -- An imported module declares 30 ASSUMEs, and each export reads the first of
  -- them, so each is refused once ('ExportAssumeReached', 40 problems). The
  -- check asks of each of the 30 whether the export reaches it. Measured on the
  -- merge of main into unstable, on 2026-12-22: 8,800,312 bytes.
  it "pays little for each ASSUME of an imported module that an export does not reach" $ do
    _ <- allocated (chainOf 1 1 5)
    (problems, bytes) <- allocated (chainOf 30 40 60)
    problems `shouldBe` 40
    bytes `shouldSatisfy` (< 15 * megabyte)

  -- The same exports with the 30 ASSUMEs in the file itself, where each is an
  -- input of the export that reads it and nothing is refused. The export check
  -- found them with a walk of the rules that each export calls, made again for
  -- each export: 132,533,896 bytes (measured on 2026-12-22, on the merge of
  -- main into unstable, before the walk was shared), and 1 export over the same
  -- chain 6,259,968. Now 8,145,288, measured the same way.
  --
  -- The type checker asks the same of each export, for the ASSUMEs that take
  -- inputs and those that an input of the export is spelled like
  -- ('validateExportInputs'): 124,014,488 bytes before the walk was shared, and
  -- 8,103,280 after.
  it "pays little for each ASSUME of the file that an export reads or does not read" $ do
    _ <- allocated (chainIn 1 1 5)
    (problems, bytes) <- allocated (chainIn 30 40 60)
    problems `shouldBe` 0
    bytes `shouldSatisfy` (< 15 * megabyte)

  it "pays as little in the type checker's gate on the inputs of an export" $ do
    _ <- allocatedInputsGate (chainIn 1 1 5)
    (problems, bytes) <- allocatedInputsGate (chainIn 30 40 60)
    problems `shouldBe` 0
    bytes `shouldSatisfy` (< 15 * megabyte)

megabyte :: Int
megabyte = 1024 * 1024

-- | The checked module of a file, with the module it imports as @lib@, if it
-- does, forced before anything is counted.
checked :: (Maybe Text, Text) -> IO TypeCheckWithDepsResult
checked (lib, src) = do
  _ <- evaluate (Text.length src)
  case checkWithImports (vfsFromList [("lib", l) | Just l <- [lib]]) src of
    Left errs -> fail ("the module failed to check: " <> show errs)
    Right r -> evaluate r

-- | The export check of a file, with the bytes this thread allocates to make
-- it, and the number of problems it finds. The file is given with the module
-- @lib@ that it imports, if it does.
allocated :: (Maybe Text, Text) -> IO (Int, Int)
allocated file = do
  r <- checked file
  let imported = [ri.riTypeChecked.program | ri <- r.tcdResolvedImports]
      env = shapeEnvFromDeclares (foldMap moduleDeclares (r.tcdModule : imported)) r.tcdEntityInfo
  _ <- evaluate env
  _ <- evaluate (length imported)
  counting (length <$> evaluate (force (checkExports env imported r.tcdModule)))

-- | The type checker's gate on the inputs of an @export ('validateExportInputs'),
-- over a file, counted the same way.
allocatedInputsGate :: (Maybe Text, Text) -> IO (Int, Int)
allocatedInputsGate file = do
  r <- checked file
  _ <- evaluate (force r.tcdModule)
  counting (length <$> evaluate (force (validateExportInputs r.tcdModule)))

-- | The number an action gives, and the bytes this thread allocates to make it.
counting :: IO Int -> IO (Int, Int)
counting act = do
  a0 <- getAllocationCounter
  n <- act
  a1 <- getAllocationCounter
  pure (n, fromIntegral (a0 - a1))

-- | @e@ exports, each of which calls a chain of @h@ one-line rules, each of
-- which calls the next, and none of which reads an ASSUME. The module @lib@
-- that the file imports declares one that no export reads.
chain :: Int -> Int -> (Maybe Text, Text)
chain = chainWith 1 "lib" False

-- | As 'chain', and with @a@ ASSUMEs that the module @lib@ declares, of which
-- each export reads the first.
chainOf :: Int -> Int -> Int -> (Maybe Text, Text)
chainOf a = chainWith a "lib" True

-- | As 'chainOf', with the @a@ ASSUMEs in the file itself.
chainIn :: Int -> Int -> Int -> (Maybe Text, Text)
chainIn a = chainWith a "" True

-- | @e@ exports over a chain of @h@ rules, and @a@ ASSUMEs, declared in the
-- module @lib@, or in the file when the name is empty, and whether each export
-- reads the first of them.
chainWith :: Int -> Text -> Bool -> Int -> Int -> (Maybe Text, Text)
chainWith a home readsFirst e h =
  ( if Text.null home then Nothing else Just (Text.unlines assumed)
  , Text.unlines $
    [ "IMPORT " <> home | not (Text.null home) ] ++
    (if Text.null home then assumed else []) ++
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
          , "`export " <> tshow j <> "` n MEANS " <> helper 1 <> " n PLUS " <> tshow j <> (if readsFirst then " PLUS rate1" else "")
          ]
        | j <- [1 .. e]
        ]
  )
 where
  assumed = [ "ASSUME rate" <> tshow i <> " IS A NUMBER" | i <- [1 .. a] ]
  helper i = "`helper " <> tshow i <> "`"
  tshow = Text.pack . show
