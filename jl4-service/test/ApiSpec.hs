{-# LANGUAGE OverloadedStrings #-}

module ApiSpec (spec) where

import Backend.Api
import Data.Aeson (decode)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.Aeson.Types as Aeson
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import Test.Hspec
import Types (FunctionSummary (..), OutputSummary)

spec :: Spec
spec = do
  -- The metadata cache holds a rule's summary, and a deployment that is not
  -- compiled yet is listed from it. An entry written while the service had a
  -- contract path may hold an "isDeontic" key (that path went with card DEON,
  -- option B, 2026-12-04); it still loads, and the key is not written back.
  describe "OutputSummary" $ do
    it "refuses a duration too long to write out in full" $ do
      let summary n = Aeson.eitherDecode ("{\"casesRead\":1,\"casesProcessed\":1,\"casesIgnored\":0,\"processorDurationSec\":" <> n <> ",\"processorCasesPerSec\":1,\"processorQueuedSec\":0}") :: Either String OutputSummary
      either (`shouldContain` "at most 1024 zeros or decimal places") (const (expectationFailure "it was taken")) (summary "1e999999999")
      either expectationFailure (const (pure ())) (summary "1.5")

  describe "FunctionSummary from the metadata cache" $ do
    it "loads an entry that holds isDeontic, and does not write the key back" $ do
      let decoded :: Either String FunctionSummary
          decoded = Aeson.eitherDecode $ Aeson.encode $ Aeson.object
            [ "name" Aeson..= ("f" :: Text)
            , "description" Aeson..= ("" :: Text)
            , "parameters" Aeson..= Aeson.object
                [ "type" Aeson..= ("object" :: Text)
                , "properties" Aeson..= Aeson.object []
                , "required" Aeson..= ([] :: [Text]) ]
            , "returnType" Aeson..= ("DEONTIC Party Action" :: Text)
            , "isDeontic" Aeson..= True
            ]
          writesFlag summary = case Aeson.toJSON summary of
            Aeson.Object o -> KeyMap.member "isDeontic" o
            _ -> True
      fmap (.fsReturnType) decoded `shouldBe` Right "DEONTIC Party Action"
      fmap writesFlag decoded `shouldBe` Right False

  describe "FnLiteral JSON parsing" $ do
    it "should preserve JSON String type (not coerce to number)" $ do
      let jsonString = "{\"value\": \"5\"}"
      let parsed = decode jsonString :: Maybe Aeson.Object
      case parsed of
        Nothing -> expectationFailure "Failed to parse JSON"
        Just obj -> do
          case KeyMap.lookup "value" obj of
            Nothing -> expectationFailure "Missing 'value' field"
            Just val -> do
              let literal = Aeson.parseMaybe Aeson.parseJSON val :: Maybe FnLiteral
              literal `shouldBe` Just (FnLitString "5")

    it "should parse JSON Number as FnLitInt" $ do
      let jsonNumber = "{\"value\": 5}"
      let parsed = decode jsonNumber :: Maybe Aeson.Object
      case parsed of
        Nothing -> expectationFailure "Failed to parse JSON"
        Just obj -> do
          case KeyMap.lookup "value" obj of
            Nothing -> expectationFailure "Missing 'value' field"
            Just val -> do
              let literal = Aeson.parseMaybe Aeson.parseJSON val :: Maybe FnLiteral
              literal `shouldBe` Just (FnLitInt 5)

    it "should keep 'five' as FnLitString" $ do
      let jsonString = "{\"value\": \"five\"}"
      let parsed = decode jsonString :: Maybe Aeson.Object
      case parsed of
        Nothing -> expectationFailure "Failed to parse JSON"
        Just obj -> do
          case KeyMap.lookup "value" obj of
            Nothing -> expectationFailure "Missing 'value' field"
            Just val -> do
              let literal = Aeson.parseMaybe Aeson.parseJSON val :: Maybe FnLiteral
              literal `shouldBe` Just (FnLitString "five")

    it "should parse JSON Number with decimal as FnLitDouble" $ do
      let jsonNumber = "{\"value\": 5.5}"
      let parsed = decode jsonNumber :: Maybe Aeson.Object
      case parsed of
        Nothing -> expectationFailure "Failed to parse JSON"
        Just obj -> do
          case KeyMap.lookup "value" obj of
            Nothing -> expectationFailure "Missing 'value' field"
            Just val -> do
              let literal = Aeson.parseMaybe Aeson.parseJSON val :: Maybe FnLiteral
              literal `shouldBe` Just (FnLitDouble 5.5)

    it "should keep '5.5' string as FnLitString (not convert to double)" $ do
      let jsonString = "{\"value\": \"5.5\"}"
      let parsed = decode jsonString :: Maybe Aeson.Object
      case parsed of
        Nothing -> expectationFailure "Failed to parse JSON"
        Just obj -> do
          case KeyMap.lookup "value" obj of
            Nothing -> expectationFailure "Missing 'value' field"
            Just val -> do
              let literal = Aeson.parseMaybe Aeson.parseJSON val :: Maybe FnLiteral
              literal `shouldBe` Just (FnLitString "5.5")

    it "should preserve large integers beyond Int bounds" $ do
      let largeInt = 9999999999999999999 :: Integer
      let jsonNumber = "{\"value\": 9999999999999999999}"
      let parsed = decode jsonNumber :: Maybe Aeson.Object
      case parsed of
        Nothing -> expectationFailure "Failed to parse JSON"
        Just obj -> do
          case KeyMap.lookup "value" obj of
            Nothing -> expectationFailure "Missing 'value' field"
            Just val -> do
              let literal = Aeson.parseMaybe Aeson.parseJSON val :: Maybe FnLiteral
              literal `shouldBe` Just (FnLitInt largeInt)

    -- eleven characters that would be a thousand million digits
    it "refuses a number too long to write out in full, and says so" $ do
      let literal t = Aeson.eitherDecode t :: Either String FnLiteral
          refused = either (`shouldContain` "at most 1024 zeros or decimal places") (expectationFailure . take 200 . show)
      refused (literal "1e999999999")
      refused (literal "-15e1025")
      literal "1e1024" `shouldBe` Right (FnLitInt (10 ^ (1024 :: Int)))
      literal "0e999999999" `shouldBe` Right (FnLitInt 0)
      either length (length . show) (literal "1.5e-999999999") `shouldSatisfy` (< 200)

  describe "FnLiteral FromHttpApiData (query parameters)" $ do
    it "should infer type from query parameter string" $ do
      parseTextAsFnLiteral "5" `shouldBe` FnLitInt 5
      parseTextAsFnLiteral "5.5" `shouldBe` FnLitDouble 5.5
      parseTextAsFnLiteral "true" `shouldBe` FnLitBool True
      parseTextAsFnLiteral "false" `shouldBe` FnLitBool False
      parseTextAsFnLiteral "five" `shouldBe` FnLitString "five"

    it "should parse quoted strings as FnLitString" $ do
      parseTextAsFnLiteral "\"five\"" `shouldBe` FnLitString "five"
      parseTextAsFnLiteral "\"5\"" `shouldBe` FnLitString "5"

  describe "FnArguments JSON parsing" $ do
    it "parses arguments wrapper format" $ do
      let json = "{\"arguments\": {\"x\": 42}}"
      case decode json :: Maybe FnArguments of
        Nothing -> expectationFailure "Failed to parse FnArguments"
        Just fa -> do
          fa.fnArguments `shouldBe` Map.fromList [("x", Just (FnLitInt 42))]

    -- startTime and events were for a contract rule, which cannot be deployed;
    -- a client that still sends them is answered as if it had not.
    it "ignores startTime and events" $ do
      let json = "{\"arguments\": {\"state\": true}, \"startTime\": 0, \"events\": []}"
      case decode json :: Maybe FnArguments of
        Nothing -> expectationFailure "Failed to parse FnArguments"
        Just fa -> fa.fnArguments `shouldBe` Map.fromList [("state", Just (FnLitBool True))]

    it "rejects missing arguments key" $ do
      let json = "{\"x\": 42}"
      (decode json :: Maybe FnArguments) `shouldBe` Nothing

    it "handles null argument values as Nothing" $ do
      let json = "{\"arguments\": {\"x\": null, \"y\": 5}}"
      case decode json :: Maybe FnArguments of
        Nothing -> expectationFailure "Failed to parse FnArguments"
        Just fa ->
          fa.fnArguments `shouldBe` Map.fromList [("x", Nothing), ("y", Just (FnLitInt 5))]
