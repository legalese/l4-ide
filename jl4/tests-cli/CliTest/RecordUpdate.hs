-- | A translator reads a record update as the record it means
-- (specs\/todo\/RECORD-UPDATE-SPEC.md R3.1).
--
-- Each test runs one command on two modules of the same name: one writes
-- @BUT WITH@, the other writes each of those records out in full. The outputs
-- have to be the same. A translator that stopped elaborating updates would
-- answer differently on the first, or refuse it.
module CliTest.RecordUpdate (spec, fixtures) where

import Control.Monad (forM, forM_)
import Data.List (isInfixOf, sort)
import System.Directory (listDirectory)
import System.Exit (ExitCode(..))
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

import CliTest.Common

copied, writtenOut :: FilePath
copied     = fixtureDir </> "record-update" </> "copied" </> "applicant.l4"
writtenOut = fixtureDir </> "record-update" </> "written-out" </> "applicant.l4"

fixtures :: [FilePath]
fixtures = [copied, writtenOut]

spec :: FilePath -> Spec
spec bin =
  describe "a record update translates as the record written out" $ do
    forM_ ["dmn", "catala"] \format ->
      it ("l4 export " <> format) $ do
        Output code1 out1 _ <- runL4 bin ["export", format, copied]
        Output code2 out2 _ <- runL4 bin ["export", format, writtenOut]
        (code1, code2) `shouldBe` (ExitSuccess, ExitSuccess)
        -- The year the update writes has to reach the output, or the two
        -- could agree on saying nothing.
        out1 `shouldSatisfy` ("2040" `isInfixOf`)
        out1 `shouldBe` out2

    it "l4 prove --emit-smt" $ do
      let scripts file = withSystemTempDirectory "l4-record-update-smt" \dir -> do
            Output code _ _ <- runL4 bin ["prove", file, "--emit-smt", dir]
            code `shouldBe` ExitSuccess
            names <- sort <$> listDirectory dir
            forM names \name -> do
              text <- readFile (dir </> name)
              length text `seq` pure (name, text)
      fromCopy <- scripts copied
      fromWhole <- scripts writtenOut
      length fromCopy `shouldBe` 1
      fromCopy `shouldBe` fromWhole
