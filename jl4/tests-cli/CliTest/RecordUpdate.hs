-- | What the commands make of a record update
-- (specs\/todo\/RECORD-UPDATE-SPEC.md R3.1).
--
-- A translator reads it as the record it means. Each of those tests runs one
-- command on two modules of the same name: one writes @BUT WITH@, the other
-- writes each of those records out in full. The outputs have to be the same. A
-- translator that stopped elaborating updates would answer differently on the
-- first, or refuse it.
--
-- @l4 render@ words it as written, and has to say where it ends.
module CliTest.RecordUpdate (spec, fixtures) where

import Control.Monad (forM, forM_)
import Data.List (isInfixOf, sort)
import System.Directory (listDirectory)
import System.Exit (ExitCode(..))
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

import CliTest.Common

copied, writtenOut, prose :: FilePath
copied     = fixtureDir </> "record-update" </> "copied" </> "applicant.l4"
writtenOut = fixtureDir </> "record-update" </> "written-out" </> "applicant.l4"
prose      = fixtureDir </> "record-update" </> "prose.l4"

fixtures :: [FilePath]
fixtures = [copied, writtenOut, prose]

spec :: FilePath -> Spec
spec bin = translators bin >> rendering bin

rendering :: FilePath -> Spec
rendering bin =
  describe "l4 render brackets a BUT WITH that is part of something larger" $ do
    let saying phrases = do
          Output code out _ <- runL4 bin ["render", prose, "--format", "text"]
          code `shouldBe` ExitSuccess
          forM_ phrases \phrase -> out `shouldSatisfy` (phrase `isInfixOf`)
    it "where a field is read from it" $
      saying
        [ "(the applicant but with age is 41)'s age"
        , "(the applicant but with age is 42) is a resident"
        ]
    it "where it is compared, or passed to a rule" $
      saying
        [ "(the applicant but with age is 43) is the applicant"
        , "for (the applicant but with age is 44) and the applicant"
        ]
    it "and brackets a call that it changes a copy of" $
      saying ["(senior for the applicant and the applicant) but with age is 46"]
    it "but not where it is the whole of the sentence" $
      saying ["means the applicant but with age is 45."]

translators :: FilePath -> Spec
translators bin =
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
