-- | Black-box tests of the errors that say @TYPICALLY@ and @WITHAL@ have been
-- removed ('L4.TypeCheck.Types.TypicallyRemoved'): the author's file gives one
-- for each clause under @l4 check@ (the fixtures of @jl4/examples/not-ok/tc@
-- pin their words), and @l4 batch@, which checks the author's source again
-- with a wrapper after it that declares the inputs' defaults with a
-- @TYPICALLY@ of its own, gives none of them in a row's @diagnostics@, neither
-- when the row is answered nor when the program fails to check.
-- The fixtures here no longer write a @TYPICALLY@, so what is left is that a
-- program that does not check gives its own error under @l4 batch@, and no
-- text about a removed word. The same filter is tested below the CLI, where it
-- is made, in @jl4-lsp@'s @DiagnosticCodesSpec@.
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

clash, clashRows :: FilePath
clash = dir </> "clash.l4"
clashRows = dir </> "clash.json"

fixtures :: [FilePath]
fixtures = [clash, clashRows]

-- | The rows @l4 batch@ printed, one JSON object a line.
rowsOf :: String -> [Value]
rowsOf sout = [ v | l <- lines sout, Right v <- [Aeson.eitherDecode (BSL8.fromStrict (TE.encodeUtf8 (T.pack l)))] ]

spec :: FilePath -> Spec
spec bin = describe "the TYPICALLY deprecation warning, in l4 check and in l4 batch" $ do

  it "l4 batch of a program that does not check gives its error and no deprecation warning" $ do
    Output code sout serr <- runL4 bin ["batch", clash, "--inputs", clashRows, "-e", "with grace"]
    code `shouldBe` ExitFailure 1
    -- the row failed on the wrapper's clash with the file's own InputArgs: the checker's error is in it
    case rowsOf sout of
      [row] -> show (objField row "diagnostics") `shouldSatisfy` ("check/ambiguous-type" `isInfixOf`)
      other -> expectationFailure ("expected one row, got " <> show (length other))
    (sout <> serr) `shouldNotSatisfy` ("deprecated" `isInfixOf`)
