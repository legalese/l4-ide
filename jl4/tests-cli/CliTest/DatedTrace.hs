-- | Black-box test for Time Units U4 (accepted 2026-12-02), condition 2: on a
-- #TRACE that starts at a DATE, every instant @l4 run@ prints is a date with
-- its weekday, never the day number the machine counts in (1 June 2026 is
-- 740132). The corpus file runs every shape the dated printer covers: a
-- residual after events and with none, a BEFORE date, a window not yet open,
-- RAND, ROR, an EVERY roll call, breaches, an early act, a time of day, and
-- each form of start. A path that skipped the renderer would print a
-- six-digit serial, which this test finds wherever it lands.
module CliTest.DatedTrace (spec, fixtures) where

import Data.Char (isDigit)
import Data.List (isInfixOf)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import Test.Hspec

import CliTest.Common

datedTrace :: FilePath
datedTrace = "examples" </> "ok" </> "dated-trace.l4"

fixtures :: [FilePath]
fixtures = [datedTrace]

-- | Every run of six digits or more. A date, a time and a source position
-- are all shorter.
serials :: String -> [String]
serials s = case dropWhile (not . isDigit) s of
  "" -> []
  s' -> let (ds, rest) = span isDigit s' in [ ds | length ds >= 6 ] <> serials rest

spec :: FilePath -> Spec
spec bin = describe "dated traces (Time Units U4)" $
  it "l4 run prints every instant of a dated trace as a date, and no day number" $ do
    Output code sout serr <- runL4 bin ["run", datedTrace]
    (code, serr) `shouldBe` (ExitSuccess, serr)
    -- the run happened: the ruling's own example, 30 June 2026, a Tuesday
    sout `shouldSatisfy` ("BEFORE 2026-06-30, Tuesday" `isInfixOf`)
    serials (sout <> serr) `shouldBe` []
