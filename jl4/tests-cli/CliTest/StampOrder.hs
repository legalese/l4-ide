-- | Black-box tests for legalese/l4-ide#1325: a @#TRACE@ that starts at a number
-- works out each time that is written as a name before its events run, so that
-- the events can be put in time order. The run may never reach the event a time
-- belongs to, so the working out is held to what a trace that is not put in
-- order would have done: it is bounded in a budget of its own and outside the
-- directive's counted budgets, a time or memory limit passed in it stops the
-- run, and it performs no effect (the effects are not run here: they reach the network and
-- the process environment, and a ledger write is refused in
-- @jl4-core/test/LedgerSubstrateSpec.hs@).
module CliTest.StampOrder (spec, fixtures) where

import Data.List (isInfixOf)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import Test.Hspec

import CliTest.Common

dir :: FilePath
dir = "tests-cli" </> "fixtures" </> "stamp-order"

unreachedSpin, counted :: FilePath
unreachedSpin = dir </> "unreached-spin.l4"
counted = dir </> "counted.l4"

fixtures :: [FilePath]
fixtures = [unreachedSpin, counted]

spec :: FilePath -> Spec
spec bin = describe "a time written as a name, worked out before its event is reached (legalese/l4-ide#1325)" $ do
  -- the time of the event never ends; the payment before it ends the contract
  it "stops the run when a limit on memory is passed while a time is worked out, as it would if the event were reached" $ do
    Output ec sout _ <- runL4 bin ["run", "--max-eval-memory-mb", "5", unreachedSpin]
    ec `shouldBe` ExitFailure 1
    sout `shouldSatisfy` ("I stopped the run: this allocated more than 5 MB" `isInfixOf`)
    -- and the trace after it is not evaluated
    sout `shouldSatisfy` ("I did not evaluate this: the run stopped at" `isInfixOf`)

  it "does not count the steps of a time against --max-steps: it is worked out outside the counted budgets, once" $ do
    -- `count down 3000` applies a function 3000 times: with a limit of 2500 a run that counted
    -- them would stop, as it does when the same time is not worked out first (an EVALTRACE)
    Output ec sout _ <- runL4 bin ["run", "--max-steps", "2500", counted]
    ec `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("FULFILLED" `isInfixOf`)
    sout `shouldNotSatisfy` ("I stopped evaluating" `isInfixOf`)
