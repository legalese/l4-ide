{-# LANGUAGE OverloadedStrings #-}

-- | What may follow the last thing a line annotation reads, as the lexer says it
-- ('restOfLineIsBlankOrComment'), and the whitespace it is built on
-- ('isHorizontalSpace').
--
-- The question belongs to the lexer, which already reads a tab, a no-break space
-- and the carriage return of a CRLF line ending as whitespace. An annotation
-- that asks it does not have to know what a line ending is: @\@modals@ asks it,
-- and its own tests (UnknownAnnotationSpec) hold only one CRLF file, end to end.
module LexerLineEndSpec (spec) where

import Base
import Data.Char (isSpace)

import L4.Lexer (isHorizontalSpace, restOfLineIsBlankOrComment)

import Test.Hspec
import Text.Megaparsec (getInput, runParser)

-- | The answer for a text, and what the question left unread.
answerFor :: Text -> Maybe (Bool, Text)
answerFor src = either (const Nothing) Just (runParser ((,) <$> restOfLineIsBlankOrComment <*> getInput) "line-end-spec" src)

spec :: Spec
spec = do
  describe "isHorizontalSpace" $ do
    it "is the whitespace the lexer reads, less the newline" $
      [ c | c <- ['\0' .. '\x2fff'], isSpace c /= (c == '\n' || isHorizontalSpace c) ] `shouldBe` []

    it "includes the carriage return of a CRLF line ending, a tab and a no-break space" $
      all isHorizontalSpace ['\r', '\t', ' ', '\160'] `shouldBe` True

    it "does not include the newline, or anything that is not whitespace" $
      any isHorizontalSpace ['\n', 'a', '-', '@'] `shouldBe` False

  describe "restOfLineIsBlankOrComment" $ do
    forM_ [ ("nothing", "")
          , ("a newline", "\n")
          , ("a CRLF line ending", "\r\n")
          , ("spaces, then a CRLF line ending", "   \r\n")
          , ("a tab", "\t\n")
          , ("a no-break space", "\160\n")
          , ("spaces at the end of the file", "  ")
          , ("a lone carriage return at the end of the file", "\r")
          , ("a comment", "-- a comment")
          , ("a comment after spaces, then a CRLF line ending", "  -- a comment\r\n")
          , ("the bare comment marker", "--")
          , ("a line that ends, and text on the next one", "\r\nmore text\n")
          ] $ \ (what, src) ->
      it ("says yes to " <> what) $
        answerFor src `shouldBe` Just (True, src)

    forM_ [ ("text", "more\n")
          , ("a carriage return, then text", "\rmore\n")
          , ("spaces, then text, then a comment", " x -- c\n")
          , ("one hyphen", "-\n")
          , ("one hyphen and text", "- x")
          ] $ \ (what, src) ->
      it ("says no to " <> what) $
        answerFor src `shouldBe` Just (False, src)
