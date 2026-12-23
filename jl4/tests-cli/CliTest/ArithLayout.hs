-- | Black-box tests for legalese/l4-ide#1234: arithmetic over several lines is
-- grouped by the columns of its operators, and no command said so. The warning
-- @lint/arithmetic-layout-changed@ names both groupings where the layout
-- changes what a sum is worth. It is a warning: the file is still checked and
-- run, the amounts are what they were, and no exit status changes.
module CliTest.ArithLayout (spec, fixtures) where

import Data.List (isInfixOf)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import Test.Hspec

import CliTest.Common

dir :: FilePath
dir = "tests-cli" </> "fixtures" </> "arith-layout"

amounts, clean, goldened :: FilePath
amounts = dir </> "amounts.l4"
clean = dir </> "clean.l4"
goldened = "examples" </> "not-ok" </> "nlg" </> "arithmetic-layout-changed.l4"

fixtures :: [FilePath]
fixtures = [amounts, clean, goldened]

code :: String
code = "lint/arithmetic-layout-changed"

-- | How many lines of the output name the code: each diagnostic prints its
-- code on a line of its own.
occurrences :: String -> String -> Int
occurrences needle = length . filter (needle `isInfixOf`) . lines

spec :: FilePath -> Spec
spec bin = describe "arithmetic over several lines (legalese/l4-ide#1234)" $ do
  it "l4 check warns of the four layouts that change the sum, names both groupings, and exits 0" $ do
    Output ec sout serr <- runL4 bin ["check", amounts]
    ec `shouldBe` ExitSuccess
    let out = sout <> serr
    occurrences code out `shouldBe` 4
    out `shouldSatisfy` ("(200 TIMES 1) PLUS 7" `isInfixOf`)
    out `shouldSatisfy` ("200 TIMES (1 PLUS 7)" `isInfixOf`)
    out `shouldSatisfy` ("(100 MINUS 10) MINUS 5" `isInfixOf`)
    out `shouldSatisfy` ("100 MINUS (10 MINUS 5)" `isInfixOf`)

  it "l4 run still runs the file, exit 0, with the amounts the layouts give" $ do
    Output ec sout serr <- runL4 bin ["run", amounts]
    ec `shouldBe` ExitSuccess
    let out = sout <> serr
    occurrences code out `shouldBe` 4
    -- the results of the seven #EVALs, in order
    [ l | l <- lines out, l `elem` ["  207", "  1600", "  95"] ]
      `shouldBe` ["  207", "  1600", "  1600", "  207", "  95", "  95", "  207"]

  it "l4 check says nothing of a layout that gives the same sum" $ do
    Output ec sout serr <- runL4 bin ["check", clean]
    ec `shouldBe` ExitSuccess
    (sout <> serr) `shouldNotSatisfy` (code `isInfixOf`)

  it "l4 check warns once for each run, in the goldened example" $ do
    Output ec sout serr <- runL4 bin ["check", goldened]
    ec `shouldBe` ExitSuccess
    occurrences code (sout <> serr) `shouldBe` 9
