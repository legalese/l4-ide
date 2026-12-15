-- | Black-box tests for smucclaw/l4-ide#1167: how @l4 run@ words a breach.
--
-- A broken prohibition (@SHANT@, @MUST NOT@) is worded as a violation at the
-- instant of the act that broke it, and a missed @MUST@ keeps saying that a
-- deadline was surpassed. The wording lives in the printer that @l4 run@'s
-- text, @l4 run --json@'s @value@ and @l4 explore@'s state keys share, so each
-- of the three is read here.
module CliTest.BreachText (spec, fixtures) where

import Data.Aeson (Value (..))
import Data.Foldable (toList)
import Data.List (isInfixOf)
import qualified Data.Text as T
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import Test.Hspec

import CliTest.Common

dir :: FilePath
dir = "tests-cli" </> "fixtures" </> "breach-text"

prohibition :: FilePath
prohibition = dir </> "prohibition.l4"

fixtures :: [FilePath]
fixtures = [prohibition]

-- | Everything on one line, single spaces: the printer indents a breach over
-- many lines and a test should not depend on how many.
flat :: String -> String
flat = unwords . words . filter (/= '\r')

violation, missedDeadline :: String
violation = "violated the prohibition binding party Tenant who must not do the action sublet the violation was at 3"
missedDeadline = "surpassed the deadline of party Landlord who had to do obligatory action MUST repair before their deadline, which was at 5"

spec :: FilePath -> Spec
spec bin = describe "how l4 run words a breach (smucclaw/l4-ide#1167)" $ do
  it "words a broken SHANT as a violation at the instant of the act, in the text" $ do
    Output code sout _ <- runL4 bin ["run", prohibition]
    code `shouldBe` ExitSuccess
    flat sout `shouldSatisfy` (violation `isInfixOf`)
    flat sout `shouldNotSatisfy` ("obligatory action MUST NOT" `isInfixOf`)

  it "keeps the missed-deadline wording for a MUST" $ do
    Output code sout _ <- runL4 bin ["run", prohibition]
    code `shouldBe` ExitSuccess
    flat sout `shouldSatisfy` (missedDeadline `isInfixOf`)

  it "gives the same words in --json's value" $ do
    env <- jsonEnvelope bin ["run", "--json", prohibition]
    case objField env "results" of
      Just (Array rs) -> do
        let values = [ T.unpack v | r <- toList rs, Just (String v) <- [objField r "value"] ]
        map flat values `shouldSatisfy` \ vs ->
          any (violation `isInfixOf`) vs && any (missedDeadline `isInfixOf`) vs
      other -> expectationFailure ("expected a results array, got " <> show other)

  it "gives the same words in the state keys of l4 explore" $ do
    Output code sout _ <- runL4 bin ["explore", prohibition, "--json"]
    code `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("violated the prohibition binding party" `isInfixOf`)
    sout `shouldNotSatisfy` ("obligatory action MUST NOT" `isInfixOf`)
