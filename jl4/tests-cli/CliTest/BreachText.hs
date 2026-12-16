-- | Black-box tests for smucclaw/l4-ide#1167: how @l4 run@ words a breach.
--
-- A broken prohibition (@SHANT@, @MUST NOT@) is worded as a violation at the
-- instant of the act that broke it, and a missed @MUST@ keeps saying that a
-- deadline was surpassed. The wording lives in the printer that @l4 run@'s
-- text, @l4 run --json@'s @value@ and @l4 explore@'s state keys share, so each
-- of the three is read here.
--
-- A declared breach (@LEST BREACH BY p BECAUSE r@) says when it took effect
-- in the text surfaces, @l4 run@'s among them (the editor's, the REPL's and
-- the jl4-test goldens' are read in @jl4\/examples\/ok\/declared-breach-instant.l4@),
-- and not in @--json@'s @value@ or the state keys of @l4 explore@, which are
-- machine-readable output: explore's keys have never held a declared
-- breach's instant, so adding it would split states that are one today.
-- (Explore does tell a missed deadline or a violated prohibition apart by its
-- instant, but treats a declared breach the same whatever its instant.)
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

declared :: FilePath
declared = dir </> "declared-breach.l4"

fixtures :: [FilePath]
fixtures = [prohibition, declared]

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

  describe "a declared breach says when it took effect, in the text and not in the data" $ do
    it "says it on a number trace, after the reason" $ do
      Output code sout _ <- runL4 bin ["run", declared]
      code `shouldBe` ExitSuccess
      flat sout `shouldSatisfy`
        ("DEONTIC BREACHED: BREACH BY Tenant BECAUSE \"rent unpaid\" AT 30" `isInfixOf`)

    it "says the deadline, and not the instant of the late act that showed the breach" $ do
      Output _ sout _ <- runL4 bin ["run", declared]
      T.count (T.pack "BECAUSE \"rent unpaid\" AT 30") (T.pack (flat sout)) `shouldBe` 2
      flat sout `shouldNotSatisfy` (" AT 45" `isInfixOf`)

    it "says it as a date on a dated trace" $ do
      Output _ sout _ <- runL4 bin ["run", declared]
      flat sout `shouldSatisfy`
        ("BREACH BY Tenant BECAUSE \"rent unpaid\" AT 2026-07-01, Wednesday" `isInfixOf`)

    it "says it for a breach that names nobody and gives no reason" $ do
      Output _ sout _ <- runL4 bin ["run", declared]
      flat sout `shouldSatisfy` ("DEONTIC BREACHED: BREACH AT 5" `isInfixOf`)

    it "says each entry's own instant when a compound names several declared breaches" $ do
      Output _ sout _ <- runL4 bin ["run", declared]
      flat sout `shouldSatisfy`
        ("BY Tenant BECAUSE \"no notice\" AT 5 BY Landlord BECAUSE \"no reply\" AT 8" `isInfixOf`)

    it "says nothing of an instant for a contract that was fulfilled" $ do
      Output _ sout _ <- runL4 bin ["run", declared]
      flat sout `shouldSatisfy` ("Result: FULFILLED Trace:" `isInfixOf`)

    it "leaves --json's value as it was" $ do
      env <- jsonEnvelope bin ["run", "--json", declared]
      case objField env "results" of
        Just (Array rs) -> do
          let values = [ T.unpack v | r <- toList rs, Just (String v) <- [objField r "value"] ]
          map flat values `shouldSatisfy` any (== "DEONTIC BREACHED: BREACH BY Tenant BECAUSE \"rent unpaid\"")
          map flat values `shouldSatisfy` all (not . (" AT " `isInfixOf`))
        other -> expectationFailure ("expected a results array, got " <> show other)

    it "leaves the state keys of l4 explore as they were" $ do
      -- exit 2 here: the coverage line names an act it could not try, because
      -- the action binds `rent`, which the what-if cannot choose
      Output _ sout _ <- runL4 bin ["explore", declared, "--json"]
      sout `shouldSatisfy` ("BECAUSE \\\"rent unpaid\\\"" `isInfixOf`)
      sout `shouldNotSatisfy` ("\\n  AT " `isInfixOf`)
      -- an instant written inline after a compound's entry would not start a
      -- line, so look for it where such an entry ends
      sout `shouldSatisfy` ("BECAUSE \\\"no notice\\\"" `isInfixOf`)
      sout `shouldNotSatisfy` ("\\\"no notice\\\" AT" `isInfixOf`)
      sout `shouldSatisfy` ("BECAUSE \\\"no reply\\\"" `isInfixOf`)
      sout `shouldNotSatisfy` ("\\\"no reply\\\" AT" `isInfixOf`)
