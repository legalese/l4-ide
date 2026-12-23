{-# LANGUAGE OverloadedStrings #-}

module CodeGenSpec (spec) where

import Test.Hspec
import Test.QuickCheck (property)
import Test.QuickCheck.Instances ()

import Control.Monad (forM_)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as AesonKey
import qualified Data.ByteString.Lazy as LBS
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Text.Encoding
import Backend.Api (TraceLevel (..))
import Backend.CodeGen (inputFieldName, transformJsonKeys, escapeAsL4String, generateEvalWrapper, GeneratedCode (..), AnswerShape (..), RequiredInput (..))
import Language.LSP.Protocol.Types (Uri (..), toNormalizedUri)
import L4.Lexer (TLiterals (..), TokenType (..), computedPayload, execLexer, showStringLit)
import L4.TypeCheck.Environment (boolean, date, list, maybeType, number)

spec :: SpecWith ()
spec = describe "CodeGen" $ do
  -- A function with no inputs has nothing to decode, so its wrapper is a bare
  -- #EVAL, and handleEvalResult must not look for a JUST around the answer.
  describe "answerShape of a function with no inputs" $ do
    it "is Bare for an ordinary function" $
      fmap (.answerShape) (generateEvalWrapper "f" [] [] [] Map.empty (Aeson.object []) TraceNone)
        `shouldBe` Right Bare

  -- The wrapper unwraps every input that is neither a BOOLEAN nor a MAYBE,
  -- GIVENs before ASSUMEs, and reads a DATE from a string. The dates of a list
  -- are read by JSONDECODE, so a list of them is not such a string.
  describe "requiredInputs" $
    it "lists the inputs the wrapper cannot go on without, in its order" $
      fmap (.requiredInputs)
        (generateEvalWrapper "f"
          [("a", number), ("b", boolean), ("c", maybeType number), ("d", date), ("h", list date)]
          []
          [("e", number), ("f", date), ("g", maybeType date)]
          Map.empty (Aeson.object []) TraceNone)
        `shouldBe` Right
          [ RequiredInput "a" False Nothing
          , RequiredInput "d" False (Just "DATE")
          , RequiredInput "h" False Nothing
          , RequiredInput "e" True Nothing
          , RequiredInput "f" True (Just "DATE")
          ]

  describe "inputFieldName" $ do
    it "adds (input) suffix to simple names" $ do
      inputFieldName "x" `shouldBe` "x (input)"
      inputFieldName "value" `shouldBe` "value (input)"

    it "adds (input) suffix to names with spaces" $ do
      inputFieldName "musk service role" `shouldBe` "musk service role (input)"
      inputFieldName "first value" `shouldBe` "first value (input)"

    it "handles empty string" $ do
      inputFieldName "" `shouldBe` " (input)"

  describe "transformJsonKeys" $ do
    it "transforms top-level object keys" $ do
      let input = Aeson.object
            [ ("x", Aeson.Number 1)
            , ("y", Aeson.Number 2)
            ]
          expected = Aeson.object
            [ ("x (input)", Aeson.Number 1)
            , ("y (input)", Aeson.Number 2)
            ]
      transformJsonKeys input `shouldBe` expected

    it "transforms keys with spaces" $ do
      let input = Aeson.object
            [ ("musk service role", Aeson.String "CEO")
            , ("board approved", Aeson.Bool True)
            ]
          expected = Aeson.object
            [ ("musk service role (input)", Aeson.String "CEO")
            , ("board approved (input)", Aeson.Bool True)
            ]
      transformJsonKeys input `shouldBe` expected

    it "does not transform nested object keys" $ do
      let input = Aeson.object
            [ ("person", Aeson.object
                [ ("name", Aeson.String "Alice")
                , ("age", Aeson.Number 30)
                ])
            ]
          expected = Aeson.object
            [ ("person (input)", Aeson.object
                [ ("name", Aeson.String "Alice")
                , ("age", Aeson.Number 30)
                ])
            ]
      transformJsonKeys input `shouldBe` expected

    it "passes through non-object values unchanged" $ do
      transformJsonKeys (Aeson.String "test") `shouldBe` Aeson.String "test"
      transformJsonKeys (Aeson.Number 42) `shouldBe` Aeson.Number 42
      transformJsonKeys (Aeson.Bool True) `shouldBe` Aeson.Bool True
      transformJsonKeys Aeson.Null `shouldBe` Aeson.Null

    it "passes through arrays unchanged" $ do
      let input = Aeson.toJSON [1 :: Int, 2, 3]
      transformJsonKeys input `shouldBe` input

  describe "escapeAsL4String" $ do
    it "wraps JSON in quotes" $ do
      let result = escapeAsL4String (Aeson.object [("x", Aeson.Number 1)])
      Text.head result `shouldBe` '"'
      Text.last result `shouldBe` '"'

    it "handles nested objects (the original bug)" $ do
      -- This was the actual failing case: nested record type parameters
      let input = Aeson.object
            [ ("applicant", Aeson.object
                [ ("age", Aeson.Number 43)
                , ("risk-score", Aeson.Number 0.5)
                , ("is-existing-customer", Aeson.Bool False)
                ])
            ]
          result = escapeAsL4String input
          -- Strip outer quotes to get the string content as L4 would see it
          inner = Text.drop 1 $ Text.dropEnd 1 result
      -- The inner content should NOT contain \\ (escaped backslash)
      -- because the JSON for this input has no backslashes at all.
      -- The old bug: naive quote replacement turned Aeson's \" into \\"
      Text.isInfixOf "\\\\" inner `shouldBe` False

    it "escapes backslashes in string values" $ do
      -- String value with a backslash: JSON encodes \ as \\
      -- L4 string must then escape those backslashes too, so \\\\ in L4
      let input = Aeson.object [("path", Aeson.String "C:\\Users")]
          result = escapeAsL4String input
          inner = Text.drop 1 $ Text.dropEnd 1 result
      -- Must contain \\\\ (two escaped backslashes = one literal \\ in JSON)
      Text.isInfixOf "\\\\\\\\" inner `shouldBe` True

    it "escapes quotes in string values" $ do
      -- String value containing quotes: JSON encodes " as \"
      -- L4 string must escape both the backslash and the quote
      let input = Aeson.object [("name", Aeson.String "John \"Doe\"")]
          result = escapeAsL4String input
          inner = Text.drop 1 $ Text.dropEnd 1 result
      -- Must contain \\\" (escaped backslash + escaped quote)
      Text.isInfixOf "\\\\\\\"" inner `shouldBe` True

  -- The lexer's own writer of string literals is what writes the request
  -- payload, so it has to read back as the text it was given.
  describe "showStringLit" $ do
    it "reads back unchanged for awkward text" $
      forM_ awkwardTexts $ \s ->
        (s, decodedString (showStringLit s)) `shouldBe` (s, Just s)

    it "reads back unchanged for arbitrary text" $
      property $ \s -> decodedString (showStringLit s) == Just s

    it "hands a request payload to the decoder unchanged" $
      forM_ awkwardTexts $ \s -> do
        let payload = Aeson.object [("a key", Aeson.String s), (AesonKey.fromText s, Aeson.Bool True)]
        fmap (Aeson.eitherDecode . LBS.fromStrict . Text.Encoding.encodeUtf8) (decodedString (escapeAsL4String payload))
          `shouldBe` Just (Right payload)

-- ----------------------------------------------------------------------------
-- Helpers
-- ----------------------------------------------------------------------------

-- | Text with the characters that are awkward to write: quotes, backslashes, a
-- backtick, line breaks, other control characters, and text that looks like an
-- escape.
awkwardTexts :: [Text]
awkwardTexts =
  [ "\"", "\\", "\\\"", "\"\"", "a\"b", "a\\b", "\\\"x\\", "`", "a`b", "`a`"
  , "line\nbreak", "tab\tstop", "nul\0char", "cr\rhere", "bell\a", "\DEL", "\1", "\US"
  , "a\x2028 b", "a\x2029 b", "\xa0", "caf\xe9\&5", "\xe9" <> "5", "\x1F600" <> "7", "\x1F600"
  , "\\u0001", "\\n", "\\1234", "\\&", "{-", "-}", "--", "a b"
  , Text.replicate 3000 "ab\"\\" <> "`"
  ]

-- | The tokens of a text that are not spaces or comments, or the reason it does not lex.
significant :: Text -> Either String [TokenType]
significant src =
  case execLexer (toNormalizedUri (Uri "file:///codegen-spec")) src of
    Left errs -> Left (show errs)
    Right toks -> Right [ p | t <- toks, let p = computedPayload t, not (isSpace p) ]
  where
    isSpace = \case
      TSpaces _ -> True
      _ -> False

-- | The value of a text that lexes as exactly one string literal.
decodedString :: Text -> Maybe Text
decodedString src = case significant src of
  Right [TLiterals (TStringLit _ decoded)] -> Just decoded
  _ -> Nothing
