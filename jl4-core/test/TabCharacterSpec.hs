{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE OverloadedRecordDot #-}

-- | A tab character outside a string, a comment and an annotation is a lexer
-- error, @parse/tab-character@, with one error for each run of tabs.
--
-- A tab inside any of those is part of one token whose text is free, and
-- stays legal. The golden fixtures under @jl4\/examples\/not-ok\/tc\/tab-*.l4@
-- and @jl4\/examples\/ok\/tab-in-*.l4@ show the same rule through @l4 check@;
-- these tests pin the ranges, the counts and the edges.
module TabCharacterSpec (spec) where

import Base
import qualified Base.Text as Text

import L4.Lexer
  ( LexFix (..)
  , PError (..)
  , PosToken (..)
  , TIdentifiers (..)
  , TSpaces (..)
  , TokenType (..)
  , computedPayload
  , displayTokenType
  , execLexer
  , execLexerTabsAllowed
  , tabSpaces
  )
import L4.Parser (execProgramParserWithHintPass)
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..), SrcSpan (..))
import Test.Hspec

specUri :: NormalizedUri
specUri = toNormalizedUri (Uri "file:///tab-character-spec")

-- | The errors the lexer gives for a source; none when it lexes.
errorsOf :: Text -> [PError]
errorsOf src = either toList (const []) (execLexer specUri src)

-- | Where each error of a source starts and ends: line, column, line, column.
rangesOf :: Text -> [(Int, Int, Int, Int)]
rangesOf src =
  [ (e.range.start.line, e.range.start.column, e.range.end.line, e.range.end.column)
  | e <- errorsOf src
  ]

-- | What the fix of the first error of a source puts in place of its tabs.
fixTextOf :: Text -> Maybe Text
fixTextOf src = case errorsOf src of
  e : _ | [fix] <- e.fixes, [(_, new)] <- fix.edits -> Just new
  _ -> Nothing

-- | The line and the column at which a source has an identifier, or a name in
-- backticks, of that spelling.
nameAt :: Text -> Text -> Maybe (Int, Int)
nameAt = nameAtWith execLexer

-- | 'nameAt', with the lexer of the caller's choice.
nameAtWith
  :: (NormalizedUri -> Text -> Either (NonEmpty PError) [PosToken])
  -> Text -> Text -> Maybe (Int, Int)
nameAtWith lexer src name = case lexer specUri src of
  Left _ -> Nothing
  Right toks -> case
    [ (t.range.start.line, t.range.start.column)
    | t <- toks
    , named (computedPayload t)
    ] of
      p : _ -> Just p
      []    -> Nothing
  where
    named = \case
      TIdentifiers (TIdentifier n) -> n == name
      TIdentifiers (TQuoted n)     -> n == name
      _                            -> False

-- | Lexes, and the tokens print back to the source.
lexesAsItStands :: Text -> Expectation
lexesAsItStands src = case execLexer specUri src of
  Left errs -> expectationFailure ("the lexer refused the source: " <> show errs)
  Right toks -> Text.concat [ displayTokenType (computedPayload t) | t <- toks ] `shouldBe` src

spec :: Spec
spec = describe "a tab character" $ do
  describe "outside a string, a comment and an annotation" $ do
    it "is refused, at the tab, with its code and in words that name the place and the fix" $ do
      let src = "DECIDE x IS\n\t1\n"
      case errorsOf src of
        [e] -> do
          e.code `shouldBe` "parse/tab-character"
          e.origin `shouldBe` "lexer"
          e.fixes `shouldBe`
            [ MkLexFix
                { title = "Replace the tab with spaces, up to the next multiple of 8 columns"
                , edits = [(e.range, Text.replicate 8 " ")]
                }
            ]
          e.range `shouldBe` MkSrcSpan (MkSrcPos 2 1) (MkSrcPos 2 2)
          e.message `shouldSatisfy` Text.isInfixOf "line 2, column 1"
          e.message `shouldSatisfy` Text.isInfixOf "Replace it with spaces."
        other -> expectationFailure ("expected one error, got " <> show other)

    it "is one error for a run of tabs side by side, which names the columns it covers" $ do
      let src = "DECIDE x IS\n\t\t\t1\n"
      rangesOf src `shouldBe` [(2, 1, 2, 4)]
      case errorsOf src of
        [e] -> do
          e.message `shouldSatisfy` Text.isInfixOf "3 tab characters at line 2, columns 1 to 3"
          e.message `shouldSatisfy` Text.isInfixOf "Replace them with spaces."
        other -> expectationFailure ("expected one error, got " <> show other)

    it "is one error for each run, so a file is fixed in one pass" $
      rangesOf "DECIDE x\tIS\t\t1\n\n\tAND\n"
        `shouldBe` [(1, 9, 1, 10), (1, 12, 1, 14), (3, 1, 3, 2)]

    it "is refused between two tokens, after a keyword, and at the end of a line" $ do
      rangesOf "DECIDE x IS 1\t+ 2\n" `shouldBe` [(1, 14, 1, 15)]
      rangesOf "GIVEN\tn IS A NUMBER\n" `shouldBe` [(1, 6, 1, 7)]
      rangesOf "DECIDE x IS 1\t\n" `shouldBe` [(1, 14, 1, 15)]

    it "is refused on a line of nothing else" $
      rangesOf "DECIDE x IS 1\n\t\nDECIDE y IS 2\n" `shouldBe` [(2, 1, 2, 2)]

    it "is refused after the herald of an annotation that takes nothing" $
      rangesOf "@nonassertable\tDECIDE x IS 1\n" `shouldBe` [(1, 15, 1, 16)]

    it "is refused inside a backtick name, in the same words as anywhere else" $ do
      let src = "DECIDE `two\twords` IS 2\n"
      case errorsOf src of
        [e] -> do
          e.code `shouldBe` "parse/tab-character"
          e.range `shouldBe` MkSrcSpan (MkSrcPos 1 12) (MkSrcPos 1 13)
          e.message `shouldSatisfy` Text.isInfixOf "line 1, column 12"
        other -> expectationFailure ("expected one error, got " <> show other)

    it "is found at its column, however many tabs in strings and comments came before on the line" $ do
      -- the string holds a tab and ends in column 17, so the tab after it is at 18
      rangesOf "DECIDE x IS \"a\tb\"\t+ 1\n" `shouldBe` [(1, 18, 1, 19)]
      rangesOf "DECIDE x IS {- a\tb -}\t1\n" `shouldBe` [(1, 22, 1, 23)]

    it "has a fix that puts spaces up to the next multiple of 8 columns in each tab's place" $ do
      -- the tab is the ninth character, the seventh, and the fourteenth after a
      -- two-byte one, which a count of bytes would get wrong
      fixTextOf "DECIDE x\tIS 1\n" `shouldBe` Just (Text.replicate 8 " ")
      fixTextOf "DECIDE\tx IS 1\n" `shouldBe` Just (Text.replicate 2 " ")
      fixTextOf "DECIDE `\233` IS\t1\n" `shouldBe` Just (Text.replicate 3 " ")
      -- a run: the first tab goes to column 8, and the second adds eight
      fixTextOf "DECIDE\t\tx IS 1\n" `shouldBe` Just (Text.replicate 10 " ")
      fixTextOf "DECIDE x IS\n\t\tIF 1\n" `shouldBe` Just (Text.replicate 16 " ")
      tabSpaces 0 1 `shouldBe` Text.replicate 8 " "
      tabSpaces 7 1 `shouldBe` " "
      tabSpaces 8 1 `shouldBe` Text.replicate 8 " "
      tabSpaces 4 2 `shouldBe` Text.replicate 12 " "

    it "names its fix for a run of tabs in the plural" $
      case errorsOf "DECIDE\t\tx IS 1\n" of
        [e] -> map (.title) e.fixes `shouldBe` ["Replace the tabs with spaces, each up to the next multiple of 8 columns"]
        other -> expectationFailure ("expected one error, got " <> show other)

    it "reaches the parser, which gives the same error, and the other consumers of the lexer" $
      case execProgramParserWithHintPass specUri "DECIDE x IS\n\t1\n" of
        Left (e :| []) -> do
          e.code `shouldBe` "parse/tab-character"
          e.range.start `shouldBe` MkSrcPos 2 1
        other -> expectationFailure ("expected the one lexer error, got " <> show (either toList (const []) other))

    it "waits for a failure of the lexer proper, which the lexer stops at" $ do
      -- the curly apostrophe is the first failure, so the tab is not yet looked at
      map (.code) (errorsOf "DECIDE\tx IS p\x2019s\n") `shouldBe` ["parse/syntax-error"]
      -- and once it is straightened, the tab is the error
      map (.code) (errorsOf "DECIDE\tx IS p's\n") `shouldBe` ["parse/tab-character"]

  describe "inside a string, a comment or an annotation" $ do
    it "is legal in a string literal" $
      lexesAsItStands "DECIDE x IS \"Fee\tAmount\"\nDECIDE y IS \"\tindented\"\n"

    it "is legal in a line comment, however it starts" $
      lexesAsItStands "-- (a)\tmeans\n// (b)\tmeans\nDECIDE x IS 1 -- ends in a tab\t\n"

    it "is legal in a block comment, nested or not, across lines" $
      lexesAsItStands "{- one\n\ttwo {- nested\t-} three -}\n/* four\tfive */\nDECIDE x IS 1\n"

    it "is legal in the text of an annotation line, whether L4 knows the annotation or not" $
      lexesAsItStands $ Text.unlines
        [ "@desc\ta description"
        , "@nlg\tsome words"
        , "@ref\tsection 5"
        , "@export\tdefault"
        , "@future-annotation\ttext"
        , "@lang\ten"
        , "DECIDE x IS 1"
        ]

    it "is legal in an inline annotation" $
      lexesAsItStands "DECIDE x IS 1 [a\tb] <<c\td>>\n"

    it "counts as one column, and moves nothing that follows it on its line" $
      -- a block comment, a string and an inline annotation, each with a tab in
      -- it and a name after it; every name stands where it stands in the same
      -- text with a space for the tab
      forM_
        [ ("GIVEN a IS A NUMBER\n{-c\t-}b IS A NUMBER\n", "GIVEN a IS A NUMBER\n{-c -}b IS A NUMBER\n", "b", (2, 7))
        , ("DECIDE x IS \"a\tb\" + `nope`\n", "DECIDE x IS \"a b\" + `nope`\n", "nope", (1, 21))
        , ("DECIDE x IS 1 [a\tb] y\n", "DECIDE x IS 1 [a b] y\n", "y", (1, 21))
        , ("-- a\tb\nDECIDE x IS 1 {- c\t-} y\n", "-- a b\nDECIDE x IS 1 {- c -} y\n", "y", (2, 23))
        ] $ \(withTab, withSpace, name, place) -> do
          nameAt withTab name `shouldBe` Just place
          nameAt withSpace name `shouldBe` Just place

    it "is at the column L4 gives its position, which counts a wide character and an emoji as two" $ do
      -- the two ideographs are four columns, and the fix is made of the columns,
      -- so a tab at column 14 reaches 16: three spaces, where a count of
      -- characters would give five; the edit stays in characters, which is what
      -- an editor takes, so it is at character 12
      let wide = "DECIDE `\26085\26412`\tzed IS 1\n"
      rangesOf wide `shouldBe` [(1, 14, 1, 15)]
      -- the same column as the code after it has, which is the next
      nameAtWith execLexerTabsAllowed wide "zed" `shouldBe` Just (1, 15)
      case errorsOf wide of
        [e] -> do
          e.message `shouldSatisfy` Text.isInfixOf "line 1, column 14"
          e.fixes `shouldBe`
            [ MkLexFix
                { title = "Replace the tab with spaces, up to the next multiple of 8 columns"
                , edits = [(MkSrcSpan (MkSrcPos 1 12) (MkSrcPos 1 13), Text.replicate 3 " ")]
                }
            ]
        other -> expectationFailure ("expected one error, got " <> show other)
      -- a pictograph below U+FFFF is wide as well, and an editor counts it as one unit
      let pictograph = "DECIDE `\10024`\tzed IS 1\n"
      rangesOf pictograph `shouldBe` [(1, 12, 1, 13)]
      nameAtWith execLexerTabsAllowed pictograph "zed" `shouldBe` Just (1, 13)
      fixTextOf pictograph `shouldBe` Just (Text.replicate 5 " ")

    it "has no fix after a character above U+FFFF on its line, and the error stays at its column" $ do
      -- an emoji is two columns for L4 and two units of UTF-16 for an editor,
      -- and an edit is counted in characters: after one, the edit would land
      -- one place early
      let emoji = "DECIDE `x \128512`\tzed IS 1\n"
      rangesOf emoji `shouldBe` [(1, 14, 1, 15)]
      nameAtWith execLexerTabsAllowed emoji "zed" `shouldBe` Just (1, 15)
      map (.fixes) (errorsOf emoji) `shouldBe` [[]]
      map (.fixes) (errorsOf "DECIDE `x \128512` IS\t1\n") `shouldBe` [[]]
      -- an emoji later on the line, or on an earlier line, does not take it away
      fixTextOf "DECIDE x IS\t\"\128512\"\n" `shouldBe` Just (Text.replicate 5 " ")
      fixTextOf "-- \128512\nDECIDE x\tIS 1\n" `shouldBe` Just (Text.replicate 8 " ")

    it "ends the range of an annotation that holds one where a space would end it" $
      case execLexer specUri "@lang\ten\n" of
        Right (t : _) | TSpaces (TIgnoredAnnotation _ _) <- computedPayload t ->
          t.range.end `shouldBe` MkSrcPos 1 9
        other -> expectationFailure ("expected one ignored annotation first, got " <> show other)

    it "is let through by execLexerTabsAllowed, the lexer of a repair that makes no change to tabs" $ do
      either (const False) (const True) (execLexerTabsAllowed specUri "DECIDE x\tIS 1\n") `shouldBe` True
      either (const False) (const True) (execLexer specUri "DECIDE x\tIS 1\n") `shouldBe` False

    it "gives no error for a source of no tabs" $
      errorsOf "DECIDE x IS 1\n" `shouldBe` []

    it "is not looked at in a source that has none outside them, whatever else is in it" $
      errorsOf "-- a\tb\nDECIDE x IS \"c\td\" {- e\tf -}\n" `shouldBe` []
