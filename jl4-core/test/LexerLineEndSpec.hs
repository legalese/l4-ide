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
import Data.Either (isRight)
import qualified Data.Text as Text

import L4.Lexer (isHorizontalSpace, isLineEnd, restOfLineIsBlankOrComment, whitespace)

import Test.Hspec
import Text.Megaparsec (eof, getInput, runParser)

-- | The answer for a text, and what the question left unread.
answerFor :: Text -> Maybe (Bool, Text)
answerFor src = either (const Nothing) Just (runParser ((,) <$> restOfLineIsBlankOrComment <*> getInput) "line-end-spec" src)

-- | Whether the lexer's 'whitespace' reads a character, and all of it.
readAsWhitespace :: Char -> Bool
readAsWhitespace c = isRight (runParser (whitespace <* eof) "line-end-spec" (Text.singleton c))

spec :: Spec
spec = do
  describe "isHorizontalSpace" $ do
    -- Run the lexer's own 'whitespace' on each character, so that the claim "built
    -- on the lexer's class" is held by what the lexer does and not by how the
    -- class is spelled. U+3000 is the last character 'Data.Char.isSpace' accepts;
    -- the range goes a little past it.
    it "is the whitespace the lexer reads, less the line end" $
      [ c | c <- ['\0' .. '\x30ff'], readAsWhitespace c /= (isLineEnd c || isHorizontalSpace c) ] `shouldBe` []

    it "includes the carriage return of a CRLF line ending, a tab and a no-break space" $
      all isHorizontalSpace ['\r', '\t', ' ', '\160'] `shouldBe` True

    it "does not include the newline, or anything that is not whitespace" $
      any isHorizontalSpace ['\n', 'a', '-', '@'] `shouldBe` False

    it "leaves the carriage return out of the line end" $
      isLineEnd '\r' `shouldBe` False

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
          , ("a comment that starts with two slashes", "// a comment")
          , ("a two-slash comment after a tab, then a CRLF line ending", "\t// a comment\r\n")
          , ("a line that ends, and text on the next one", "\r\nmore text\n")
          ] $ \ (what, src) ->
      it ("says yes to " <> what) $
        answerFor src `shouldBe` Just (True, src)

    forM_ [ ("text", "more\n")
          , ("a carriage return, then text", "\rmore\n")
          , ("spaces, then text, then a comment", " x -- c\n")
          , ("one hyphen", "-\n")
          , ("one hyphen and text", "- x")
          , ("one slash", "/ x\n")
          ] $ \ (what, src) ->
      it ("says no to " <> what) $
        answerFor src `shouldBe` Just (False, src)
