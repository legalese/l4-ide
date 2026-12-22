{-# LANGUAGE OverloadedStrings #-}

module MaybeLiftSpec (spec) where

import Test.Hspec

import Data.Text (Text)
import Language.LSP.Protocol.Types (Uri (..), toNormalizedUri)

import Backend.MaybeLift (liftTypeToMaybe, stringConversionFn)
import L4.Annotation (emptyAnno)
import L4.Syntax
  ( Name (MkName)
  , RawName (NormalName)
  , Resolved (Def)
  , Type' (TyApp)
  , Unique (MkUnique)
  )
import L4.TypeCheck.Environment (boolean, date, datetime, eitherType, list, maybeType, number, string, time)

-- | A type a module declares, applied to arguments: @named "Box" [number]@ is
-- @Box OF NUMBER@.
named :: Text -> [Type' Resolved] -> Type' Resolved
named name =
  TyApp emptyAnno $
    Def
      (MkUnique 't' 1 (toNormalizedUri (Uri "file:///maybe-lift-spec")))
      (MkName emptyAnno (NormalName name))

spec :: SpecWith ()
spec = describe "MaybeLift" $ do
  -- The type is read from the type, and not from the text it prints as: the
  -- printer brackets a type argument that has arguments of its own, which a
  -- reading by the prefixes @MAYBE @ and @LIST OF @ took for another kind of type.
  describe "liftTypeToMaybe" $ do
    -- Primitives get wrapped in MAYBE
    it "lifts BOOLEAN to MAYBE BOOLEAN" $ do
      liftTypeToMaybe boolean `shouldBe` "MAYBE BOOLEAN"

    it "lifts NUMBER to MAYBE NUMBER" $ do
      liftTypeToMaybe number `shouldBe` "MAYBE NUMBER"

    it "lifts STRING to MAYBE STRING" $ do
      liftTypeToMaybe string `shouldBe` "MAYBE STRING"

    -- DATE gets converted to STRING (JSON has no date type)
    it "lifts DATE to MAYBE STRING" $ do
      liftTypeToMaybe date `shouldBe` "MAYBE STRING"

    -- TIME and DATETIME are converted from a STRING as a DATE is
    it "lifts TIME and DATETIME to MAYBE STRING" $ do
      liftTypeToMaybe time `shouldBe` "MAYBE STRING"
      liftTypeToMaybe datetime `shouldBe` "MAYBE STRING"

    it "converts MAYBE TIME and MAYBE DATETIME to MAYBE STRING" $ do
      liftTypeToMaybe (maybeType time) `shouldBe` "MAYBE STRING"
      liftTypeToMaybe (maybeType datetime) `shouldBe` "MAYBE STRING"

    -- Already-MAYBE types stay what the rule takes (no double-wrap). The
    -- printer writes a MAYBE with its OF.
    it "keeps MAYBE BOOLEAN unchanged" $ do
      liftTypeToMaybe (maybeType boolean) `shouldBe` "MAYBE OF BOOLEAN"

    it "keeps MAYBE NUMBER unchanged" $ do
      liftTypeToMaybe (maybeType number) `shouldBe` "MAYBE OF NUMBER"

    it "keeps MAYBE STRING unchanged" $ do
      liftTypeToMaybe (maybeType string) `shouldBe` "MAYBE OF STRING"

    -- MAYBE DATE must become MAYBE STRING for JSON compatibility
    it "converts MAYBE DATE to MAYBE STRING" $ do
      liftTypeToMaybe (maybeType date) `shouldBe` "MAYBE STRING"

    -- MAYBE complex types stay as-is (no double-wrap)
    it "keeps MAYBE of custom type unchanged" $ do
      liftTypeToMaybe (maybeType (named "Corporate Event" [])) `shouldBe` "MAYBE OF `Corporate Event`"

    it "keeps MAYBE of record type unchanged" $ do
      liftTypeToMaybe (maybeType (named "Person" [])) `shouldBe` "MAYBE OF Person"

    -- Custom types get wrapped in MAYBE
    it "lifts custom type to MAYBE" $ do
      liftTypeToMaybe (named "Corporate Event" []) `shouldBe` "MAYBE `Corporate Event`"

    it "lifts record type to MAYBE" $ do
      liftTypeToMaybe (named "Person" []) `shouldBe` "MAYBE Person"

    -- LIST types. The list is wrapped and its elements are not: the wrapper
    -- passes the list to the rule, which takes it with the elements it declares.
    it "lifts LIST OF NUMBER" $ do
      liftTypeToMaybe (list number) `shouldBe` "MAYBE (LIST OF NUMBER)"

    it "keeps MAYBE (LIST OF NUMBER) as the rule takes it" $ do
      liftTypeToMaybe (maybeType (list number)) `shouldBe` "MAYBE OF (LIST OF NUMBER)"

    -- A type of more than one word is bracketed, or the field does not parse
    it "brackets a type with arguments" $ do
      liftTypeToMaybe (eitherType string number) `shouldBe` "MAYBE (EITHER OF STRING, NUMBER)"
      liftTypeToMaybe (named "Box" [number]) `shouldBe` "MAYBE (Box OF NUMBER)"
      liftTypeToMaybe (named "My Box" [number]) `shouldBe` "MAYBE (`My Box` OF NUMBER)"

    it "brackets the element of a LIST that has arguments" $ do
      liftTypeToMaybe (list (eitherType string number)) `shouldBe` "MAYBE (LIST OF (EITHER OF STRING, NUMBER))"

    it "lifts a LIST OF (MAYBE NUMBER) and a LIST OF (LIST OF NUMBER) as a whole" $ do
      liftTypeToMaybe (list (maybeType number)) `shouldBe` "MAYBE (LIST OF (MAYBE OF NUMBER))"
      liftTypeToMaybe (list (list number)) `shouldBe` "MAYBE (LIST OF (LIST OF NUMBER))"
      liftTypeToMaybe (list (list (maybeType number))) `shouldBe` "MAYBE (LIST OF (LIST OF (MAYBE OF NUMBER)))"

    it "keeps MAYBE (LIST OF (MAYBE NUMBER)) as the rule takes it" $ do
      liftTypeToMaybe (maybeType (list (maybeType number))) `shouldBe` "MAYBE OF (LIST OF (MAYBE OF NUMBER))"

    -- The dates in a list stay dates: JSONDECODE reads them by their type, and
    -- the wrapper has no string of its own to convert.
    it "keeps the DATE, TIME or DATETIME of a LIST" $ do
      liftTypeToMaybe (list date) `shouldBe` "MAYBE (LIST OF DATE)"
      liftTypeToMaybe (list time) `shouldBe` "MAYBE (LIST OF TIME)"
      liftTypeToMaybe (list datetime) `shouldBe` "MAYBE (LIST OF DATETIME)"
      liftTypeToMaybe (list (maybeType date)) `shouldBe` "MAYBE (LIST OF (MAYBE OF DATE))"
      liftTypeToMaybe (maybeType (list date)) `shouldBe` "MAYBE OF (LIST OF DATE)"

    -- A name is told from a built-in by what it is, and not by how it is spelled
    it "does not read a declared type named like a built-in as the built-in" $ do
      liftTypeToMaybe (named "DATE" []) `shouldBe` "MAYBE DATE"
      liftTypeToMaybe (named "LIST" [number]) `shouldBe` "MAYBE (LIST OF NUMBER)"
      liftTypeToMaybe (maybeType (named "MAYBE" [number])) `shouldBe` "MAYBE OF (MAYBE OF NUMBER)"

  -- The wrapper converts an input exactly when it declares it as a MAYBE STRING
  -- that the rule does not take as one. TODATE was applied to every type with one
  -- argument that ends in a DATE, a LIST OF DATE among them, which does not check.
  describe "stringConversionFn" $ do
    it "converts a DATE, a TIME and a DATETIME, and a MAYBE of each" $ do
      map stringConversionFn [date, time, datetime]
        `shouldBe` [Just "TODATE", Just "TOTIME", Just "TODATETIME"]
      map (stringConversionFn . maybeType) [date, time, datetime]
        `shouldBe` [Just "TODATE", Just "TOTIME", Just "TODATETIME"]

    it "converts no other type with a DATE in it" $ do
      map stringConversionFn
        [ list date, list (maybeType date), maybeType (list date)
        , maybeType (maybeType date), named "Box" [date], maybeType (named "Box" [date]) ]
        `shouldBe` replicate 6 Nothing

    it "converts no type but the built-in" $ do
      map stringConversionFn [string, number, named "DATE" [], maybeType (named "DATE" [])]
        `shouldBe` replicate 4 Nothing
