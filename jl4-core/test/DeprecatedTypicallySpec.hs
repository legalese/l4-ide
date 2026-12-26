{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE OverloadedRecordDot #-}
-- | The @TYPICALLY@ and @WITHAL@ deprecation warnings
-- ('L4.TypeCheck.Types.DeprecatedTypically', 'L4.TypeCheck.Types.DeprecatedWithal')
-- at the API boundary: each is a warning and never an error, so a module that
-- carries them still checks successfully; there is one for each clause or each
-- @WITHAL@, not one for each declaration; a section @GIVEN@'s default is
-- warned of once and an @ASSUME@'s not at all (the @ASSUME@ warning speaks of
-- it); a module that imports a file that uses @TYPICALLY@ is not warned for
-- the import's clauses; and the message says what to write instead and where
-- to read more.
module DeprecatedTypicallySpec (spec) where

import Control.Monad (forM_)
import Test.Hspec
import Data.Text (Text)
import qualified Data.Text as Text
import L4.API.VirtualFS
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import qualified L4.TypeCheck as TC
import L4.TypeCheck.Types
  ( CheckError (..)
  , CheckErrorWithContext (..)
  , CheckWarning (..)
  , DeprecatedAssumeInfo (..)
  , DeprecatedTypicallyInfo (..)
  , DeprecatedWithalInfo (..)
  , Severity (..)
  , TypicallySite (..)
  )
import L4.Syntax (rawName, rawNameToText)

-- | What a module drew: whether it checked, then each warning about @TYPICALLY@,
-- about @WITHAL@ and about @ASSUME@.
data Drawn = Drawn
  { ok :: Bool
  , typically :: [DeprecatedTypicallyInfo]
  , withal :: [DeprecatedWithalInfo]
  , assume :: [DeprecatedAssumeInfo]
  , everything :: [CheckErrorWithContext]
  }

checkIn :: VFS -> Text -> IO Drawn
checkIn vfs source = case checkWithImports vfs source of
  Left errs -> fail ("parse/import: " <> Text.unpack (Text.unlines errs))
  Right r -> pure Drawn
    { ok = r.tcdSuccess
    , typically = [ i | MkCheckErrorWithContext (CheckWarning (DeprecatedTypically i)) _ <- r.tcdErrors ]
    , withal = [ i | MkCheckErrorWithContext (CheckWarning (DeprecatedWithal i)) _ <- r.tcdErrors ]
    , assume = [ i | MkCheckErrorWithContext (CheckWarning (DeprecatedAssume i)) _ <- r.tcdErrors ]
    , everything = r.tcdErrors
    }

check :: Text -> IO Drawn
check = checkIn emptyVFS

-- | The text a warning's range covers, for a range on one line.
covered :: Text -> Maybe SrcRange -> Maybe Text
covered source = \ case
  Just r | r.start.line == r.end.line ->
    let line = Text.lines source !! (r.start.line - 1)
    in Just (Text.take (r.end.column - r.start.column + 1) (Text.drop (r.start.column - 1) line))
  _ -> Nothing

-- | The message each warning about @TYPICALLY@ or @WITHAL@ gives, as the user reads it.
messages :: Drawn -> [Text]
messages d =
  [ Text.unlines (TC.prettyCheckError err)
  | MkCheckErrorWithContext err@(CheckWarning w) _ <- d.everything
  , case w of { DeprecatedTypically {} -> True; DeprecatedWithal {} -> True; _ -> False }
  ]

nameOf :: DeprecatedTypicallyInfo -> Text
nameOf i = rawNameToText (rawName i.name)

ownerOf :: DeprecatedTypicallyInfo -> Maybe Text
ownerOf i = rawNameToText . rawName <$> i.owner

-- | The address of the manual page: the file on @unstable@, until the page is on @main@.
url :: Text
url = "https://github.com/legalese/l4-ide/blob/unstable/doc/reference/types/defaults-without-typically.md"

caution :: Text
caution = "The replacements can change an answer, some of them with no message, so read the manual page before changing the file."

-- | A warning in its short form: four lines, no more. The first says that the
-- keyword is deprecated and that nothing breaks, the second which use this is,
-- the third is the caution, the fourth is the address alone on its line. All the
-- advice, site by site, is on the manual page.
shortForm :: Text -> Text -> Text -> Expectation
shortForm keyword which msg =
  Text.lines msg `shouldBe`
    [ keyword <> " is deprecated and is to be removed; the file still checks, runs and exports as before."
    , which
    , caution
    , url
    ]

spec :: Spec
spec = describe "TYPICALLY and WITHAL deprecation warnings" $ do
  describe "a rule's GIVEN" $ do
    let source = Text.unlines
          [ "GIVEN rate IS A NUMBER TYPICALLY 3"
          , "      grace IS A NUMBER TYPICALLY 14"
          , "      base IS A NUMBER"
          , "GIVETH A NUMBER"
          , "`scaled` MEANS base TIMES rate PLUS grace"
          ]

    it "warns once for each clause, never as an error, and the module still checks" $ do
      d <- check source
      d.ok `shouldBe` True
      map nameOf d.typically `shouldBe` ["rate", "grace"]
      map (.site) d.typically `shouldBe` [TypicallyOnInput, TypicallyOnInput]
      map (.value) d.typically `shouldBe` ["3", "14"]
      -- an input of a rule is named after the rule it is written in
      map ownerOf d.typically `shouldBe` [Just "scaled", Just "scaled"]
      d.withal `shouldBe` []
      map TC.severity d.everything `shouldBe` [SWarn, SWarn]

    it "anchors each warning on the TYPICALLY text and the default after it" $ do
      d <- check source
      map (covered source . (.range)) d.typically `shouldBe` [Just "TYPICALLY 3", Just "TYPICALLY 14"]

    it "says in four lines which use it is, that the replacements can change an answer, and where to read more" $ do
      d <- check source
      case messages d of
        [rate, grace] -> do
          shortForm "TYPICALLY" "This one gives the input `rate` of `scaled` the standard value 3." rate
          shortForm "TYPICALLY" "This one gives the input `grace` of `scaled` the standard value 14." grace
          -- no date, no release, no ticket number
          rate `shouldNotSatisfy` Text.isInfixOf "2026"
          rate `shouldNotSatisfy` Text.isInfixOf "release"
          rate `shouldNotSatisfy` Text.isInfixOf "ruled"
        other -> expectationFailure ("expected two warnings, got " <> show (length other))

    it "warns for an input of a lambda too, once" $ do
      let lambda = Text.unlines
            [ "GIVETH A FUNCTION FROM NUMBER TO NUMBER"
            , "doubler MEANS GIVEN n IS A NUMBER TYPICALLY 2 YIELD n TIMES 2"
            ]
      d <- check lambda
      d.ok `shouldBe` True
      map nameOf d.typically `shouldBe` ["n"]
      map (.site) d.typically `shouldBe` [TypicallyOnLambdaInput]
      case messages d of
        [m] -> shortForm "TYPICALLY" "This one gives the input `n` of a function the standard value 2." m
        other -> expectationFailure ("expected one warning, got " <> show (length other))
      -- the default's own range runs on over the space before YIELD
      map (fmap Text.stripEnd . covered lambda . (.range)) d.typically `shouldBe` [Just "TYPICALLY 2"]

  describe "a section's GIVEN" $ do
    let source = Text.unlines
          [ "§ `Rates`"
          , "    GIVEN `the rate` IS A NUMBER TYPICALLY 3"
          , ""
          , "GIVETH A NUMBER"
          , "doubled MEANS `the rate` TIMES 2"
          ]

    it "warns exactly once for its default, and the ASSUME it elaborates into draws none" $ do
      d <- check source
      d.ok `shouldBe` True
      map nameOf d.typically `shouldBe` ["the rate"]
      map (.site) d.typically `shouldBe` [TypicallyOnSectionInput]
      map (covered source . (.range)) d.typically `shouldBe` [Just "TYPICALLY 3"]
      d.assume `shouldBe` []
      length d.everything `shouldBe` 1

    it "warns for each parameter of the section's GIVEN that has a default, and for no other" $ do
      d <- check $ Text.unlines
        [ "§ `Rates`"
        , "    GIVEN `the rate` IS A NUMBER TYPICALLY 3"
        , "          `the cap` IS A NUMBER"
        , "          `the floor` IS A NUMBER TYPICALLY 1"
        , ""
        , "GIVETH A NUMBER"
        , "banded MEANS `the rate` PLUS `the cap` PLUS `the floor`"
        ]
      map nameOf d.typically `shouldBe` ["the rate", "the floor"]

    it "says in four lines that it is a section input" $ do
      d <- check source
      case messages d of
        [m] -> shortForm "TYPICALLY" "This one gives the section input `the rate` the standard value 3." m
        other -> expectationFailure ("expected one warning, got " <> show (length other))

    it "draws none for a type parameter with a default, which is an error of its own" $ do
      d <- check $ Text.unlines
        [ "§ `Kinds`"
        , "    GIVEN `some type` IS A TYPE TYPICALLY 42"
        ]
      d.typically `shouldBe` []

  describe "a record's field" $ do
    let source = Text.unlines
          [ "DECLARE Colour IS ONE OF Red, Green"
          , ""
          , "DECLARE Paint"
          , "  HAS colour IS A Colour TYPICALLY Red"
          , "      coats  IS A NUMBER"
          , "      rush   IS A BOOLEAN TYPICALLY FALSE"
          ]

    it "warns once for each field that has a default, naming the field and the record" $ do
      d <- check source
      d.ok `shouldBe` True
      map nameOf d.typically `shouldBe` ["colour", "rush"]
      map ownerOf d.typically `shouldBe` [Just "Paint", Just "Paint"]
      map (.site) d.typically `shouldBe` [TypicallyOnRecordField, TypicallyOnRecordField]
      map (covered source . (.range)) d.typically `shouldBe` [Just "TYPICALLY Red", Just "TYPICALLY FALSE"]

    it "says in four lines which field of which record" $ do
      d <- check source
      case messages d of
        [colour, rush] -> do
          shortForm "TYPICALLY" "This one gives the field `colour` of `Paint` the standard value Red." colour
          shortForm "TYPICALLY" "This one gives the field `rush` of `Paint` the standard value FALSE." rush
        other -> expectationFailure ("expected two warnings, got " <> show (length other))

  describe "a payload field of an enum constructor" $ do
    let source = Text.unlines
          [ "DECLARE Shape IS ONE OF"
          , "  Circle HAS radius IS A NUMBER TYPICALLY 1"
          , "  Rect HAS width IS A NUMBER TYPICALLY 2"
          , "           height IS A NUMBER"
          , "  Dot"
          ]

    it "warns once for each payload field that has a default, naming the constructor" $ do
      d <- check source
      d.ok `shouldBe` True
      map nameOf d.typically `shouldBe` ["radius", "width"]
      map ownerOf d.typically `shouldBe` [Just "Circle", Just "Rect"]
      map (.site) d.typically `shouldBe` [TypicallyOnPayloadField, TypicallyOnPayloadField]
      map (covered source . (.range)) d.typically `shouldBe` [Just "TYPICALLY 1", Just "TYPICALLY 2"]

    it "says in four lines which field of which constructor" $ do
      d <- check source
      case messages d of
        [radius, width] -> do
          shortForm "TYPICALLY" "This one gives the field `radius` of `Circle` the standard value 1." radius
          shortForm "TYPICALLY" "This one gives the field `width` of `Rect` the standard value 2." width
        other -> expectationFailure ("expected two warnings, got " <> show (length other))

  describe "WITHAL" $ do
    let source = Text.unlines
          [ "DECLARE Paint"
          , "  HAS coats IS A NUMBER TYPICALLY 2"
          , "      rush  IS A BOOLEAN TYPICALLY FALSE"
          , ""
          , "GIVETH A Paint"
          , "`stock paint` MEANS Paint WITHAL"
          , ""
          , "GIVETH A Paint"
          , "`another paint` MEANS Paint WITHAL"
          ]

    it "warns once for each use, as well as for the clauses it takes" $ do
      d <- check source
      d.ok `shouldBe` True
      length d.withal `shouldBe` 2
      map (rawNameToText . rawName . (.name)) d.withal `shouldBe` ["Paint", "Paint"]
      map (covered source . (.range)) d.withal `shouldBe` [Just "Paint WITHAL", Just "Paint WITHAL"]
      map nameOf d.typically `shouldBe` ["coats", "rush"]

    it "says in four lines which record it builds" $ do
      d <- check source
      case [ m | m <- messages d, "WITHAL is deprecated" `Text.isPrefixOf` m ] of
        [w, _] -> shortForm "WITHAL" "This one builds `Paint` from the standard value of every field." w
        other -> expectationFailure ("expected two WITHAL warnings, got " <> show (length other))

    it "never gives more than four lines, whatever the site" $ do
      d <- check $ Text.unlines
        [ "DECLARE Shape IS ONE OF"
        , "  Circle HAS radius IS A NUMBER TYPICALLY 1"
        , "  Dot"
        , ""
        , "DECLARE Paint HAS coats IS A NUMBER TYPICALLY 2"
        , ""
        , "GIVEN rate IS A NUMBER TYPICALLY 3"
        , "GIVETH A NUMBER"
        , "scaled MEANS rate"
        , ""
        , "GIVETH A FUNCTION FROM NUMBER TO NUMBER"
        , "doubler MEANS GIVEN n IS A NUMBER TYPICALLY 2 YIELD n TIMES 2"
        , ""
        , "§ `Rates`"
        , "    GIVEN `the rate` IS A NUMBER TYPICALLY 3"
        , ""
        , "GIVETH A Paint"
        , "`stock paint` MEANS Paint WITHAL"
        ]
      -- one of each site kind and a WITHAL: six warnings
      length (messages d) `shouldBe` 6
      forM_ (messages d) \ m -> length (Text.lines m) `shouldSatisfy` (<= 4)

  describe "an ASSUME with a default" $ do
    it "draws the ASSUME warning only, and none of its own for the clause" $ do
      d <- check "ASSUME rate IS A NUMBER TYPICALLY 0.2"
      d.ok `shouldBe` True
      d.typically `shouldBe` []
      d.withal `shouldBe` []
      map (.replacement) d.assume `shouldBe` [Just "GIVEN rate IS A NUMBER"]

    it "points at the manual, and the line it offers leaves the TYPICALLY off" $ do
      d <- check "ASSUME rate IS A NUMBER TYPICALLY 0.2"
      case [ Text.unlines (TC.prettyCheckError err) | MkCheckErrorWithContext err@(CheckWarning (DeprecatedAssume _)) _ <- d.everything ] of
        [m] -> do
          m `shouldSatisfy` Text.isInfixOf "This one carries TYPICALLY 0.2. TYPICALLY is deprecated, and is to be"
          m `shouldSatisfy` Text.isInfixOf "so the GIVEN above leaves it off, and the file does what it does now."
          Text.lines m `shouldSatisfy` elem url
          m `shouldNotSatisfy` Text.isInfixOf "GIVEN rate IS A NUMBER TYPICALLY"
        other -> expectationFailure ("expected one warning, got " <> show (length other))

    it "does not warn twice when a section GIVEN shares the ASSUME's name" $ do
      d <- check $ Text.unlines
        [ "§ `Rates`"
        , "    GIVEN income IS A NUMBER TYPICALLY 1"
        , ""
        , "ASSUME income IS A STRING TYPICALLY \"x\""
        ]
      map (.site) d.typically `shouldBe` [TypicallyOnSectionInput]
      length d.assume `shouldBe` 1

  describe "a file that imports another" $ do
    let defs = Text.unlines
          [ "DECLARE Paint"
          , "  HAS coats IS A NUMBER TYPICALLY 2"
          , ""
          , "GIVEN rate IS A NUMBER TYPICALLY 3"
          , "GIVETH A NUMBER"
          , "`scaled` MEANS rate TIMES 2"
          ]
        vfs = vfsFromList [("defs", defs)]

    it "is not warned for the import's clauses (the importer has none of its own)" $ do
      d <- checkIn vfs $ Text.unlines
        [ "IMPORT defs"
        , ""
        , "GIVETH A Paint"
        , "`some paint` MEANS Paint WITH coats IS 5"
        ]
      d.ok `shouldBe` True
      d.typically `shouldBe` []
      d.withal `shouldBe` []

    it "is warned for its own WITHAL, and not for the clauses it takes from the import" $ do
      d <- checkIn vfs $ Text.unlines
        [ "IMPORT defs"
        , ""
        , "GIVETH A Paint"
        , "`stock paint` MEANS Paint WITHAL"
        ]
      d.ok `shouldBe` True
      length d.withal `shouldBe` 1
      d.typically `shouldBe` []

    it "is warned for its own clauses, and for no others" $ do
      d <- checkIn vfs $ Text.unlines
        [ "IMPORT defs"
        , ""
        , "GIVEN limit IS A NUMBER TYPICALLY 9"
        , "GIVETH A NUMBER"
        , "capped MEANS limit"
        ]
      map nameOf d.typically `shouldBe` ["limit"]
