{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
-- | What an IMPORT under a § heading brings into scope, and where
-- (specs/done/SECTION-IMPORTS-SPEC.md). 'ImportResolutionSpec' has the cases on
-- which files such an IMPORT reaches; the example files under
-- @jl4/examples/ok/import-under-section*.l4@ have the answers rules give.
module SectionImportSpec (spec) where

import Data.Text (Text)
import qualified Data.Text as Text
import Test.Hspec

import L4.API.VirtualFS
import L4.Parser.SrcSpan (SrcPos (..))
import L4.SectionText (splitInSectionOf)
import L4.Syntax
import L4.TypeCheck (prettyCheckErrorWithContext)

spec :: Spec
spec = describe "an IMPORT under a § heading" $ do
  describe "a name that means something outside the section too" $ do
    it "is the import's, over the same name imported at the top" $
      messages
        [ "IMPORT varnish", "§ `A`", "IMPORT paint", "#CHECK `price` 1" ] `shouldBe` Right ["NUMBER"]

    it "is the import's, over a definition in another section, and that section keeps its own" $
      messages
        [ "§ `A`", "IMPORT paint", "`a` MEANS `price` 1"
        , "§ `B`", "GIVEN n IS A NUMBER", "GIVETH A NUMBER", "`price` n MEANS n", "`b` MEANS `price` 1"
        ] `shouldBe` Right []

    it "is the nearest import's, in a section under another" $
      messages
        [ "§ `A`", "IMPORT paint", "`a` MEANS `price` 1"
        , "§§ `A, more`", "IMPORT varnish", "`b` MEANS `price` 1"
        ] `shouldBe` Right []

    it "is the section's own import, where both are imported at the top" $
      messages
        [ "IMPORT varnish", "IMPORT paint", "§ `A`", "IMPORT paint", "`a` MEANS `price` 1" ] `shouldBe` Right []

    it "is ambiguous where the section defines it itself" $
      messages
        [ "§ `A`", "IMPORT paint", "GIVEN n IS A NUMBER", "GIVETH A NUMBER", "`price` n MEANS n", "`a` MEANS `price` 1" ]
        `shouldSatisfy` anyMessage "There are multiple definitions for the identifier"

    it "is ambiguous where two imports of the section define it" $
      messages
        [ "§ `A`", "IMPORT paint", "IMPORT varnish", "`a` MEANS `price` 1" ]
        `shouldSatisfy` anyMessage "There are multiple definitions for the identifier"

    -- Only a meaning that could never be the only one that fits gives way.
    it "is told apart by type where the types differ" $
      messages
        [ "IMPORT words", "§ `A`", "IMPORT paint", "`a` MEANS `price` 1", "`b` MEANS `price` \"one\"" ] `shouldBe` Right []

    it "names a type, and that type's constructors with it" $
      messages
        [ "IMPORT varnish", "§ `A`", "IMPORT paint"
        , "GIVEN c IS A Colour", "GIVETH A NUMBER", "`shelf` c MEANS", "  CONSIDER c", "  WHEN Red THEN 1", "  WHEN Green THEN 2"
        , "`a` MEANS Red", "`b` MEANS `shelf` `a`"
        ] `shouldBe` Right []

  describe "the clauses of a rule" $
    it "read a constructor that the section imports" $
      messages
        [ "§ `A`", "IMPORT paint", "DECIDE `shelf` Red IS 1", "DECIDE `shelf` Green IS 2", "#CHECK `shelf`" ]
        `shouldBe` Right ["FUNCTION FROM Colour TO NUMBER"]

  describe "a value used where the names of its type are not in scope" $ do
    let shop = [ "§ `Shop`", "IMPORT paint", "`offer` MEANS Tin WITH colour IS Green, litres IS 5", "§ `Customer`" ]
    it "gives its fields" $
      messages (shop <> [ "#CHECK `offer`'s litres", "#CHECK `offer`'s colour" ])
        `shouldBe` Right ["NUMBER", "Colour"]

    it "gives a field by its own type, where another record's field has the name" $
      messages (shop <> [ "DECLARE Jug HAS litres IS A STRING", "GIVEN jug IS A Jug", "`j` jug MEANS jug's litres", "#CHECK `offer`'s litres" ])
        `shouldBe` Right ["NUMBER"]

    -- A call with several meanings is narrowed by what its arguments can be.
    it "gives a field to a function with several meanings" $
      messages
        (shop <>
        [ "DECLARE Jug HAS litres IS A STRING"
        , "GIVEN n IS A NUMBER", "GIVETH A NUMBER", "`label` n MEANS n"
        , "GIVEN s IS A STRING", "GIVETH A STRING", "`label` s MEANS s"
        , "#CHECK `label` (`offer`'s litres)"
        ]) `shouldBe` Right ["NUMBER"]

    -- Read as new names, each of these patterns would match every value, and
    -- all but the first would be reported as redundant.
    it "is told apart by its constructors in a CONSIDER" $
      messages (shop <> [ "`n` MEANS", "  CONSIDER `offer`'s colour", "  WHEN Red THEN 1", "  WHEN Green THEN 2" ])
        `shouldBe` Right []

    -- The type of an input of a function that is given to another is not
    -- known where its CONSIDER is read.
    it "is told apart by its constructors where its type is not known yet" $
      messages
        (shop <>
        [ "GIVEN a IS A TYPE", "      f IS A FUNCTION FROM a TO NUMBER", "      x IS AN a", "GIVETH A NUMBER", "`apply` f x MEANS f x"
        , "`n` MEANS `apply` (GIVEN c YIELD CONSIDER c"
        , "                                WHEN Red THEN 1"
        , "                                WHEN Green THEN 2) (`offer`'s colour)"
        ]) `shouldBe` Right []

    it "still binds a name that is no constructor of its type" $
      messages (shop <> [ "`n` MEANS", "  CONSIDER `offer`'s colour", "  WHEN Red THEN Red", "  WHEN other THEN other" ])
        `shouldSatisfy` onlyMessage "I could not find a definition for the identifier"

    it "does not bring its type's name with it" $
      messages (shop <> [ "GIVEN t IS A Tin", "`n` t MEANS 1" ])
        `shouldSatisfy` onlyMessage "`paint` defines it, and this file imports `paint` only under § Shop, so it is in scope only there."

  describe "the message for a name used outside the section" $ do
    it "names every heading that imports it" $
      messages
        [ "§ `A`", "IMPORT paint", "§ `B`", "IMPORT paint", "§ `C`", "`c` MEANS `price` 1" ]
        `shouldSatisfy` onlyMessage "only under § `A` and § B"

    -- A name can be in scope here with other types, as an operator is: then it
    -- is the choice between those that fails.
    it "says so too where only other meanings of the name are in scope" $
      messages
        [ "IMPORT words", "§ `A`", "IMPORT paint", "§ `B`"
        , "GIVEN s IS A BOOLEAN", "GIVETH A NUMBER", "`price` s MEANS 1", "`b` MEANS `price` 1" ]
        `shouldSatisfy` onlyMessage "`paint` also defines it, and this file imports `paint` only under § `A`"

    it "says nothing of an import whose meanings are all in scope" $
      messages
        [ "IMPORT words", "§ `A`", "IMPORT words", "§ `B`"
        , "GIVEN s IS A BOOLEAN", "GIVETH A NUMBER", "`price` s MEANS 1", "`b` MEANS `price` 1" ]
        `shouldSatisfy` \ case
          Right [m] -> not ("IMPORT" `Text.isInfixOf` m)
          _ -> False

    it "says nothing of imports for a name that no import has" $
      messages [ "§ `A`", "IMPORT paint", "§ `B`", "`b` MEANS `cost` 1" ]
        `shouldSatisfy` \ case
          Right [m] -> not ("IMPORT" `Text.isInfixOf` m)
          _ -> False

  describe "splitInSectionOf" $ do
    let split source line = case checkWithImports files (Text.unlines source) of
          Left errs -> fail (show errs)
          Right r -> do
            let (upTo, rest) = splitInSectionOf (Just (MkSrcPos line 1)) r.tcdModule (Just r.tcdModule) (Text.unlines source)
            pure (length (Text.lines upTo), length (Text.lines rest))
        file = [ "§ `A`", "IMPORT paint", "`a` MEANS 1", "§§ `A, more`", "`b` MEANS 2", "§ `B`", "`c` MEANS 3" ]
    it "cuts before the next heading, whatever its level" $ do
      split file 3 `shouldReturn` (3, 4)
      split file 5 `shouldReturn` (5, 2)
    it "leaves the text whole for a definition in the last section" $
      split file 7 `shouldReturn` (7, 0)
    it "leaves the text whole in a file with no IMPORT under a heading" $
      split ("IMPORT paint" : filter (/= "IMPORT paint") file) 3 `shouldReturn` (7, 0)
    it "does not cut a comment that ends on the line of the heading" $
      case checkWithImports files "        § `A`\n        IMPORT paint\n        `a` MEANS 1\n{- the\nrest -} § `B`\n        `c` MEANS 3\n" of
        Left errs -> fail (show errs)
        Right r -> splitInSectionOf (Just (MkSrcPos 3 1)) r.tcdModule (Just r.tcdModule) "1\n2\n3\n4\nrest -} § `B`\n6\n"
          `shouldBe` ("1\n2\n3\n4\nrest -} \n", "§ `B`\n6\n")

  describe "importsInScopeAt" $
    it "has the imports at the top and those of the sections around the place" $
      case checkWithImports files (Text.unlines [ "IMPORT words", "§ `A`", "IMPORT paint", "§§ `A, more`", "", "§ `B`", "IMPORT varnish", "" ]) of
        Left errs -> fail (show errs)
        Right r -> do
          let at line = [ rawNameToText (rawName (getActual n)) | MkImport _ n _ <- importsInScopeAt (MkSrcPos line 1) r.tcdModule ]
          map at [1, 3, 5, 8] `shouldBe` [["words"], ["words", "paint"], ["words", "paint"], ["words", "varnish"]]

files :: VFS
files = vfsFromList
  [ ("paint", Text.unlines
      [ "DECLARE Colour IS ONE OF Red, Green"
      , "DECLARE Tin HAS"
      , "  colour IS A Colour"
      , "  litres IS A NUMBER"
      , "GIVEN n IS A NUMBER"
      , "GIVETH A NUMBER"
      , "`price` n MEANS n TIMES 2"
      ])
  , ("varnish", Text.unlines
      [ "DECLARE Colour IS ONE OF Red, Clear"
      , "GIVEN n IS A NUMBER"
      , "GIVETH A NUMBER"
      , "`price` n MEANS n TIMES 3"
      ])
  , ("words", Text.unlines
      [ "GIVEN s IS A STRING"
      , "GIVETH A NUMBER"
      , "`price` s MEANS 1"
      ])
  ]

-- | Everything the check of a file says, each message on one line.
messages :: [Text] -> Either [Text] [Text]
messages source = map (Text.unwords . Text.words . Text.unlines . prettyCheckErrorWithContext) . (.tcdErrors)
  <$> checkWithImports files (Text.unlines source)

anyMessage, onlyMessage :: Text -> Either [Text] [Text] -> Bool
anyMessage part = either (const False) (any (part `Text.isInfixOf`))
onlyMessage part = \ case
  Right [m] -> part `Text.isInfixOf` m
  _ -> False
