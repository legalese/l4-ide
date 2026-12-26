{-# LANGUAGE OverloadedStrings #-}

-- | The words for a name that matches no input
-- ('L4.Presumption.unknownNamesText'), written once for every surface that
-- reports one: @l4 batch@, its @--validate-only@, the decision service's two
-- evaluation paths and the JSON decoder (legalese/l4-ide#1390).
--
-- The three reasons say three different things. The refusal where a left-out
-- input takes its @TYPICALLY@ default is review M1's, and its text must stay
-- what it was; the other two must not speak of @TYPICALLY@, because they are
-- said where no default is taken.
module PresumptionSpec (spec) where

import qualified Data.Text as Text
import Test.Hspec

import L4.Presumption
  ( UnknownName (..)
  , nearbyName
  , nearestName
  , unknownNamesText
  , unrecognisedMessage
  )

spec :: Spec
spec = describe "L4.Presumption: a name that matches no input" $ do
  describe "unknownNamesText" $ do
    it "refused where a default is taken: review M1's words, unchanged" $
      unknownNamesText UnknownRefusedForDefault "field" [("has capasity", Just "has capacity")]
        `shouldBe` "Unknown field 'has capasity' (did you mean 'has capacity'?). Something left out beside it takes its TYPICALLY default, so a name that matches nothing is refused rather than ignored, in case it misspells the one left out"

    it "unrecognisedMessage is that, for the decoder and the records it reads" $
      unrecognisedMessage "field" [("cfg.timout", Just "cfg.timeout")]
        `shouldBe` unknownNamesText UnknownRefusedForDefault "field" [("cfg.timout", Just "cfg.timeout")]

    it "refused because presumption is hard: says so, and does not speak of TYPICALLY" $ do
      let said = unknownNamesText UnknownRefusedHard "field" [("factro", Just "factor")]
      said `shouldBe` "Unknown field 'factro' (did you mean 'factor'?). Presumption is hard, so a name that matches no input is refused rather than ignored"
      said `shouldNotSatisfy` Text.isInfixOf "TYPICALLY"

    it "ignored where nothing takes a default: says it was ignored, and does not speak of TYPICALLY" $ do
      let said = unknownNamesText UnknownIgnored "parameter" [("factro", Just "factor")]
      said `shouldBe` "Unknown parameter 'factro' (did you mean 'factor'?). A name that matches no input is ignored, and the answer does not use it. Presumption hard refuses such a name"
      said `shouldNotSatisfy` Text.isInfixOf "TYPICALLY"

    it "names no guess where there is none" $ do
      unknownNamesText UnknownRefusedHard "field" [("id", Nothing)]
        `shouldBe` "Unknown field 'id'. Presumption is hard, so a name that matches no input is refused rather than ignored"
      unknownNamesText UnknownIgnored "field" [("id", Nothing)]
        `shouldBe` "Unknown field 'id'. A name that matches no input is ignored, and the answer does not use it. Presumption hard refuses such a name"

    it "puts several names in the plural, each with its own guess" $
      unknownNamesText UnknownRefusedHard "field" [("colour", Nothing), ("factro", Just "factor")]
        `shouldBe` "Unknown fields 'colour', 'factro' (did you mean 'factor'?). Presumption is hard, so a name that matches no input is refused rather than ignored"

  describe "nearbyName" $ do
    it "names the input a misspelling is near" $ do
      nearbyName "factro" ["base", "factor"] `shouldBe` Just "factor"
      nearbyName "has capasity" ["is adult", "has capacity"] `shouldBe` Just "has capacity"
      nearbyName "Factor" ["base", "factor"] `shouldBe` Just "factor"

    it "names nothing for a name that is near none: a row label, or an input the rule no longer has" $ do
      nearbyName "id" ["base"] `shouldBe` Nothing
      nearbyName "colour" ["base", "factor"] `shouldBe` Nothing
      nearbyName "factor" ["base"] `shouldBe` Nothing

    it "names nothing where nothing is declared" $
      nearbyName "factor" [] `shouldBe` Nothing

    -- every name of two letters is within two edits of every input of one or
    -- two, which is no nearness at all
    it "names no input of one letter for a short name, and none that is as short as the edits" $ do
      nearbyName "id" ["n"] `shouldBe` Nothing
      nearbyName "zz" ["d"] `shouldBe` Nothing
      nearbyName "m" ["n"] `shouldBe` Nothing
      nearbyName "ab" ["cd"] `shouldBe` Nothing

    it "keeps the guess where one edit leaves letters in common" $ do
      nearbyName "rat" ["rate"] `shouldBe` Just "rate"
      nearbyName "ab" ["ac"] `shouldBe` Just "ac"
      nearbyName "ratee" ["rate"] `shouldBe` Just "rate"
      nearbyName "factro" ["base", "factor"] `shouldBe` Just "factor"

    it "lets a longer name be further from its input" $
      nearbyName "the applicant's annual incom" ["the applicant's annual income", "base"]
        `shouldBe` Just "the applicant's annual income"

    it "leaves nearestName as review M1 uses it: the nearest whatever the distance" $
      nearestName "id" ["base"] `shouldBe` Just "base"
