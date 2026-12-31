-- | What @l4 prove@ does where it was said less than unstable's prover said,
-- or said something that was not so.
module CliTest.PortsProve (spec) where

import Control.Monad (forM_, replicateM)
import Data.List (isInfixOf, isPrefixOf, nub)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import Test.Hspec

import CliTest.Common
import CliTest.Prove (withStubSolvers)
import CliTest.StubReply (StubReply (..))

proveFixture :: String -> FilePath
proveFixture name = fixtureDir </> "prove" </> name

-- | The row of the @#ASSERT@ on this line, and the indented lines under it.
rowFor :: Int -> String -> [String]
rowFor n sout =
  case break isRow (lines sout) of
    (_, r : rest) -> r : takeWhile ("          " `isPrefixOf`) rest
    _ -> []
 where
  isRow l = case words l of
    _ : loc : "#ASSERT" : _ -> (show n <> ":") `isPrefixOf` loc
    _ -> False

verdictOf :: Int -> String -> String
verdictOf n sout = case rowFor n sout of
  (r : _) -> takeWhile (/= ' ') (dropWhile (== ' ') r)
  [] -> "<no row for line " <> show n <> ">"

-- | The row's text on one line, however it was wrapped.
saidOf :: Int -> String -> String
saidOf n = unwords . words . unwords . rowFor n

unknownReply, unsatReply :: StubReply
unknownReply = Says "unknown\n((l4_x 0.0) (l4.defined true) (l4.goal true))" 0
unsatReply = Says "unsat\n(error \"cannot get value unless after a SAT or UNKNOWN response.\")" 0

spec :: FilePath -> Spec
spec bin = describe "l4 prove, ported from unstable's" $ do
  let prove env args = runL4WithEnv (Just env) bin ("prove" : "--solver-first" : args)

  -- A limit that a trial of values went past used to stop the run, and what
  -- else was checking was refused from then on: "proved" or "unknown" as the
  -- race went, and the run ended with "I stopped the run" and status 1.
  describe "a trial of values past --max-eval-memory-mb or --eval-timeout" $ do
    let onlyAt54 = [("z3", ByPosition [("trial-limit.l4:54:", unknownReply)] unsatReply)]

    it "ends that trial alone, and gives the same answer every time" $
      withStubSolvers onlyAt54 \_ env -> do
        let once = prove env [proveFixture "trial-limit.l4", "--max-eval-memory-mb", "1000"]
        first@(Output code sout serr) <- once
        code `shouldBe` ExitFailure 3
        map (`verdictOf` sout) [54, 59] `shouldBe` ["unknown", "proved"]
        serr `shouldNotSatisfy` ("I stopped the run" `isInfixOf`)
        more <- replicateM 19 once
        nub (first : more) `shouldBe` [first]

    it "ends that trial alone under --eval-timeout too" $
      withStubSolvers onlyAt54 \_ env -> do
        Output code sout serr <- prove env [proveFixture "trial-limit.l4", "--eval-timeout", "1"]
        code `shouldBe` ExitFailure 3
        map (`verdictOf` sout) [54, 59] `shouldBe` ["unknown", "proved"]
        serr `shouldNotSatisfy` ("I stopped the run" `isInfixOf`)

    it "does not call a proof proved that it could not finish checking" $
      withStubSolvers [("z3", unsatReply)] \_ env -> do
        Output code sout _ <- prove env [proveFixture "trial-limit-some.l4", "--max-eval-memory-mb", "100"]
        code `shouldBe` ExitFailure 3
        verdictOf 10 sout `shouldBe` "unknown"
        forM_ [ "could not finish checking the proof"
              , "allocated more than the 100 MB that --max-eval-memory-mb allows" ] \said ->
          saidOf 10 sout `shouldSatisfy` (said `isInfixOf`)
