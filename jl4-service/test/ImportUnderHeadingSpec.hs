{-# LANGUAGE OverloadedStrings #-}

-- | A bundle with an IMPORT below a § heading is refused.
--
-- Such an IMPORT is not read. Until legalese/l4-ide#1437 nothing said so, and a
-- deployment was accepted whose names came from another module or from none:
-- the service treats a name that nothing defines in an @\@export@ as an input
-- the caller supplies, so the schema it published was wrong.
module ImportUnderHeadingSpec (spec) where

import Test.Hspec

import Compiler (compileBundle)
import UnresolvedImportSpec (withLog)

import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as Text

-- | An exported rule that reads `the rate`, after these lines.
exported :: [Text] -> Text
exported above = Text.unlines $
  above <>
  [ ""
  , "@export Works out a number"
  , "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "DECIDE worked x IS x TIMES `the rate`"
  ]

rates :: Text
rates = "DECIDE `the rate` IS 2\n"

-- | Why a bundle was refused, if it was.
refusal :: Map FilePath Text -> IO (Maybe Text)
refusal bundle = fmap fst $ withLog \logger ->
  either Just (const Nothing) <$> compileBundle logger "import-under-heading" bundle

spec :: Spec
spec = describe "a bundle with an IMPORT below a § heading" do
  it "compiles when the IMPORT is above the first heading, which is what the bundles below break" do
    why <- refusal $ Map.fromList
      [ ("main.l4", exported ["IMPORT rates", "", "§ Rates"])
      , ("rates.l4", rates)
      ]
    why `shouldBe` Nothing

  it "is refused when the module exists, and the error says where to move the IMPORT" do
    why <- refusal $ Map.fromList
      [ ("main.l4", exported ["§ Rates", "", "IMPORT rates"])
      , ("rates.l4", rates)
      ]
    why `shouldSatisfy` maybe False ("An IMPORT must stand before the first § heading" `Text.isInfixOf`)

  it "is refused when the module does not exist, which used to check clean" do
    why <- refusal $ Map.fromList
      [ ("main.l4", exported ["§ Rates", "", "IMPORT nosuchmodule"]) ]
    why `shouldSatisfy` maybe False ("An IMPORT must stand before the first § heading" `Text.isInfixOf`)

  it "is refused when the IMPORT is below a second heading" do
    why <- refusal $ Map.fromList
      [ ("main.l4", exported ["§ First", "", "DECIDE `a number` IS 1", "", "§ Second", "", "IMPORT rates"])
      , ("rates.l4", rates)
      ]
    why `shouldSatisfy` maybe False ("An IMPORT must stand before the first § heading" `Text.isInfixOf`)
