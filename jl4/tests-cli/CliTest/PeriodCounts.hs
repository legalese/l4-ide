-- | Black-box tests for legalese/l4-ide#1573: a count of months or years that
-- is written out and is not whole is a check error, @check/period-count-not-whole@.
-- Only for the words of the @periods@ library: a module of the author's own
-- that is called @periods@ and has a @months@ of its own is not the library.
--
-- The goldens in @examples/not-ok/tc@ cover what the check refuses; this is
-- the case they cannot, because the golden harness points @JL4_LIBRARY_PATH@
-- at the checkout's libraries, and the library there is found before any file
-- of the author's.
module CliTest.PeriodCounts (spec, fixtures) where

import Data.List (isInfixOf)
import System.Environment (getEnvironment)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import Test.Hspec

import CliTest.Common

dir :: FilePath
dir = "tests-cli" </> "fixtures" </> "own-periods"

mainFile :: FilePath
mainFile = dir </> "main.l4"

fixtures :: [FilePath]
fixtures = [mainFile, dir </> "periods.l4"]

spec :: FilePath -> Spec
spec bin = describe "a count of months or years that is not whole (legalese/l4-ide#1573)" $ do
  it "l4 check does not take a module of the author's own, called periods, for the library" $ do
    env <- getEnvironment
    -- without JL4_LIBRARY_PATH, which would name the library first
    Output ec sout serr <- runL4WithEnv (Just [ kv | kv@(k, _) <- env, k /= "JL4_LIBRARY_PATH" ]) bin ["check", mainFile]
    let out = sout <> serr
    out `shouldNotSatisfy` ("check/period-count-not-whole" `isInfixOf`)
    ec `shouldBe` ExitSuccess
