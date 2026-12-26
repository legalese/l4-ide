-- | Black-box tests of the deprecation warnings for @TYPICALLY@ and @WITHAL@
-- ('L4.TypeCheck.Types.DeprecatedTypically'): @l4 check@ gives one for each
-- clause, with the code, the words that say it is deprecated and the manual's
-- address; and @l4 batch@, which checks the author's source again with a
-- wrapper after it that declares the inputs' defaults with a @TYPICALLY@ of its
-- own, gives none of them in a row's @diagnostics@, neither when the row is
-- answered nor when the program fails to check. The same filter is tested
-- below the CLI, where it is made, in @jl4-lsp@'s @DiagnosticCodesSpec@.
module CliTest.DeprecatedTypically (spec, fixtures) where

import qualified Data.Aeson as Aeson
import Data.Aeson (Value (..))
import qualified Data.ByteString.Lazy.Char8 as BSL8
import Data.List (isInfixOf)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import Test.Hspec

import CliTest.Common

dir :: FilePath
dir = "tests-cli" </> "fixtures" </> "deprecated-typically"

defaults, defaultsRows, clash, clashRows :: FilePath
defaults = dir </> "defaults.l4"
defaultsRows = dir </> "defaults.json"
clash = dir </> "clash.l4"
clashRows = dir </> "clash.json"

fixtures :: [FilePath]
fixtures = [defaults, defaultsRows, clash, clashRows]

-- | The rows @l4 batch@ printed, one JSON object a line.
rowsOf :: String -> [Value]
rowsOf sout = [ v | l <- lines sout, Right v <- [Aeson.eitherDecode (BSL8.fromStrict (TE.encodeUtf8 (T.pack l)))] ]

spec :: FilePath -> Spec
spec bin = describe "the TYPICALLY deprecation warning, in l4 check and in l4 batch" $ do
  it "l4 check warns once for each clause, with the code, the words and the manual, and exits 0" $ do
    Output code sout serr <- runL4 bin ["check", defaults]
    let out = sout <> serr
    code `shouldBe` ExitSuccess
    length (filter ("Code:     lint/deprecated-typically" `isInfixOf`) (lines out)) `shouldBe` 2
    out `shouldSatisfy` ("TYPICALLY is deprecated and is to be removed; the file still checks, runs and exports as before." `isInfixOf`)
    out `shouldSatisfy` ("https://github.com/legalese/l4-ide/blob/unstable/doc/reference/types/defaults-without-typically.md" `isInfixOf`)
    out `shouldSatisfy` ("This one gives the field `coats` of `Paint` the standard value 2." `isInfixOf`)
    out `shouldSatisfy` ("This one gives the input `grace` of `with grace` the standard value 14." `isInfixOf`)

  -- A control: an answered row's diagnostics are empty whatever the checker said, so
  -- this one cannot fail on its own; the example below it is the one the filter decides.
  it "l4 batch answers the rows, and their diagnostics are empty" $ do
    Output code sout serr <- runL4 bin ["batch", defaults, "--inputs", defaultsRows, "-e", "with grace"]
    code `shouldBe` ExitSuccess
    let rows = rowsOf sout
    length rows `shouldBe` 2
    mapM_ (\ r -> objField r "diagnostics" `shouldBe` Just (Array mempty)) rows
    (sout <> serr) `shouldNotSatisfy` ("deprecated" `isInfixOf`)

  it "l4 batch of a program that does not check gives its error and no deprecation warning, though l4 check of the file gives two" $ do
    Output code sout serr <- runL4 bin ["batch", clash, "--inputs", clashRows, "-e", "with grace"]
    code `shouldBe` ExitFailure 1
    -- the row failed on the wrapper's clash with the file's own InputArgs: the checker's error is in it
    case rowsOf sout of
      [row] -> show (objField row "diagnostics") `shouldSatisfy` ("check/ambiguous-type" `isInfixOf`)
      other -> expectationFailure ("expected one row, got " <> show (length other))
    (sout <> serr) `shouldNotSatisfy` ("deprecated" `isInfixOf`)
    -- the control: the same file, checked as the author's file, gives the warnings
    Output _ csout cserr <- runL4 bin ["check", clash]
    length (filter ("Code:     lint/deprecated-typically" `isInfixOf`) (lines (csout <> cserr))) `shouldBe` 2
