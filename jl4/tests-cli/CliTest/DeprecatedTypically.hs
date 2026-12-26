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

removed, removedRows, removedUser, removedUserRows :: FilePath
removed = dir </> "removed.l4"
removedRows = dir </> "removed.json"
removedUser = dir </> "removed-user.l4"
removedUserRows = dir </> "removed-user.json"

fixtures :: [FilePath]
fixtures =
  [ clash, clashRows, removed, removedRows, removedUser, removedUserRows
  , dir </> "removed-lib.l4"
  ]

-- | The rows @l4 batch@ printed, one JSON object a line.
rowsOf :: String -> [Value]
rowsOf sout = [ v | l <- lines sout, Right v <- [Aeson.eitherDecode (BSL8.fromStrict (TE.encodeUtf8 (T.pack l)))] ]

spec :: FilePath -> Spec
spec bin = describe "TYPICALLY and WITHAL removed, in l4 batch" $ do

  -- The wrapper that l4 batch writes after the author's file declares each
  -- input's default with a TYPICALLY of its own, and the type-check rule drops
  -- the errors about it for a program that carries a request. The author's own
  -- file is checked with no request set, so it must still be refused.
  it "l4 batch refuses a file that writes TYPICALLY, and does not answer the row at the default" $ do
    Output code sout serr <- runL4 bin ["batch", removed, "--inputs", removedRows, "-e", "the rent is late"]
    code `shouldBe` ExitFailure 1
    (sout <> serr) `shouldSatisfy` ("TYPICALLY has been removed from L4" `isInfixOf`)
    sout `shouldNotSatisfy` ("\"status\":\"success\"" `isInfixOf`)

  it "l4 batch refuses a file that imports a library that writes TYPICALLY" $ do
    Output code sout serr <- runL4 bin ["batch", removedUser, "--inputs", removedUserRows, "-e", "scale it"]
    code `shouldBe` ExitFailure 1
    sout `shouldNotSatisfy` ("\"status\":\"success\"" `isInfixOf`)
    (sout <> serr) `shouldSatisfy` (\ o -> "TYPICALLY has been removed from L4" `isInfixOf` o || "module-has-errors" `isInfixOf` o)

  it "l4 batch of a program that does not check gives its error and no deprecation warning" $ do
    Output code sout serr <- runL4 bin ["batch", clash, "--inputs", clashRows, "-e", "with grace"]
    code `shouldBe` ExitFailure 1
    -- the row failed on the wrapper's clash with the file's own InputArgs: the checker's error is in it
    case rowsOf sout of
      [row] -> show (objField row "diagnostics") `shouldSatisfy` ("check/ambiguous-type" `isInfixOf`)
      other -> expectationFailure ("expected one row, got " <> show (length other))
    (sout <> serr) `shouldNotSatisfy` ("deprecated" `isInfixOf`)
