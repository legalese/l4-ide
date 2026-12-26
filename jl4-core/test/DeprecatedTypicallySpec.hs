{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE OverloadedRecordDot #-}
-- | The errors that say @TYPICALLY@ and @WITHAL@ have been removed
-- ('L4.TypeCheck.Types.TypicallyRemoved', 'L4.TypeCheck.Types.WithalRemoved')
-- at the API boundary: each is an error, so a module that carries one does not
-- check; there is one for each clause or each @WITHAL@, not one for each
-- declaration; a section @GIVEN@'s clause is reported once, and an @ASSUME@'s
-- as its own site; a module that imports a file that uses @TYPICALLY@ is not
-- told of the import's clauses; and the message says what to write instead and
-- where to read more.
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
  , TypicallyRemovedInfo (..)
  , WithalRemovedInfo (..)
  , Severity (..)
  , TypicallySite (..)
  )
import L4.Syntax (rawName, rawNameToText)

-- | What a module drew: whether it checked, then each error about @TYPICALLY@
-- and about @WITHAL@, and each warning about @ASSUME@.
data Drawn = Drawn
  { ok :: Bool
  , typically :: [TypicallyRemovedInfo]
  , withal :: [WithalRemovedInfo]
  , assume :: [DeprecatedAssumeInfo]
  , everything :: [CheckErrorWithContext]
  }

checkIn :: VFS -> Text -> IO Drawn
checkIn vfs source = case checkWithImports vfs source of
  Left errs -> fail ("parse/import: " <> Text.unpack (Text.unlines errs))
  Right r -> pure Drawn
    { ok = r.tcdSuccess
    , typically = [ i | MkCheckErrorWithContext (TypicallyRemoved i) _ <- r.tcdErrors ]
    , withal = [ i | MkCheckErrorWithContext (WithalRemoved i) _ <- r.tcdErrors ]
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

-- | The message each error about @TYPICALLY@ or @WITHAL@ gives, as the user reads it.
messages :: Drawn -> [Text]
messages d =
  [ Text.unlines (TC.prettyCheckError err)
  | MkCheckErrorWithContext err _ <- d.everything
  , case err of { TypicallyRemoved {} -> True; WithalRemoved {} -> True; _ -> False }
  ]

nameOf :: TypicallyRemovedInfo -> Text
nameOf i = rawNameToText (rawName i.name)

ownerOf :: TypicallyRemovedInfo -> Maybe Text
ownerOf i = rawNameToText . rawName <$> i.owner

-- | The address of the manual page: the file on @unstable@, until the page is on @main@.
url :: Text
url = "https://github.com/legalese/l4-ide/blob/unstable/doc/reference/types/defaults-without-typically.md"

-- | The advice each site gets, as the error words it.
inputAdvice, sectionAdvice, fieldAdvice, assumeAdvice, withalAdvice :: Text
inputAdvice = "Take the input as MAYBE and write the usual value in the rule with a CONSIDER that has a WHEN NOTHING THEN <value> branch and a WHEN JUST v THEN v branch, each on its own line (the page has one); every call then passes JUST <value> or NOTHING. Or delete the clause and let every caller give a value."
sectionAdvice = "A heading can no longer give a value that a call may override. Write it as a plain definition (name MEANS <value>), which no call can override; or make it an input of each rule that needs it: declare it in that rule's GIVEN (a rule written with DECIDE also names it in its head), and pass it at each call."
fieldAdvice = "Delete the clause and write the field wherever a value of this type is built, including where it was left to the default (Type WITH field IS value, other IS value); a record that leaves a field out is refused."
assumeAdvice = "Delete the clause: a run never took an ASSUME's default as the fact's value, so no answer changes. To give a fact a usual value, make it an input of the rule that needs it and write the usual value in the rule, as the first line says."
withalAdvice = "Write every field of the record out (Type WITH field IS value, other IS value) where WITHAL stood."

-- | An error in its short form: four lines, no more. The first says that the
-- keyword has been removed and what to write instead, the second which use this
-- was, the third what to write at this site, the fourth is the address alone on
-- its line. All the rest is on the manual page.
shortForm :: Text -> Text -> Text -> Text -> Expectation
shortForm keyword which advice msg =
  Text.lines msg `shouldBe`
    [ if keyword == "TYPICALLY"
        then "TYPICALLY has been removed from L4. Write the usual value in the rule instead, or require the input."
        else "WITHAL has been removed from L4. Write out every field of the record instead."
    , which
    , advice
    , url
    ]

spec :: Spec
spec = describe "TYPICALLY and WITHAL removal errors" $ do
  describe "a rule's GIVEN" $ do
    let source = Text.unlines
          [ "GIVEN rate IS A NUMBER TYPICALLY 3"
          , "      grace IS A NUMBER TYPICALLY 14"
          , "      base IS A NUMBER"
          , "GIVETH A NUMBER"
          , "`scaled` MEANS base TIMES rate PLUS grace"
          ]

    it "reports once for each clause, as an error, so the module does not check" $ do
      d <- check source
      d.ok `shouldBe` False
      map nameOf d.typically `shouldBe` ["rate", "grace"]
      map (.site) d.typically `shouldBe` [TypicallyOnInput, TypicallyOnInput]
      map (.value) d.typically `shouldBe` ["3", "14"]
      -- an input of a rule is named after the rule it is written in
      map ownerOf d.typically `shouldBe` [Just "scaled", Just "scaled"]
      d.withal `shouldBe` []
      map TC.severity d.everything `shouldBe` [SError, SError]

    it "anchors each error on the TYPICALLY text and the default after it" $ do
      d <- check source
      map (covered source . (.range)) d.typically `shouldBe` [Just "TYPICALLY 3", Just "TYPICALLY 14"]

    it "says in four lines which use it was, what to write at this site, and where to read more" $ do
      d <- check source
      case messages d of
        [rate, grace] -> do
          shortForm "TYPICALLY" "This one gave the input `rate` of `scaled` the standard value 3." inputAdvice rate
          shortForm "TYPICALLY" "This one gave the input `grace` of `scaled` the standard value 14." inputAdvice grace
          -- no date, no release, no ticket number
          rate `shouldNotSatisfy` Text.isInfixOf "2026"
          rate `shouldNotSatisfy` Text.isInfixOf "release"
          rate `shouldNotSatisfy` Text.isInfixOf "ruled"
        other -> expectationFailure ("expected two errors, got " <> show (length other))

    it "reports an input of a lambda too, once" $ do
      let lambda = Text.unlines
            [ "GIVETH A FUNCTION FROM NUMBER TO NUMBER"
            , "doubler MEANS GIVEN n IS A NUMBER TYPICALLY 2 YIELD n TIMES 2"
            ]
      d <- check lambda
      d.ok `shouldBe` False
      map nameOf d.typically `shouldBe` ["n"]
      map (.site) d.typically `shouldBe` [TypicallyOnLambdaInput]
      case messages d of
        [m] -> shortForm "TYPICALLY" "This one gave the input `n` of a function the standard value 2." inputAdvice m
        other -> expectationFailure ("expected one error, got " <> show (length other))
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

    it "reports exactly once for its default, and the ASSUME it elaborates into draws none" $ do
      d <- check source
      d.ok `shouldBe` False
      map nameOf d.typically `shouldBe` ["the rate"]
      map (.site) d.typically `shouldBe` [TypicallyOnSectionInput]
      map (covered source . (.range)) d.typically `shouldBe` [Just "TYPICALLY 3"]
      d.assume `shouldBe` []
      length d.everything `shouldBe` 1

    it "reports each parameter of the section's GIVEN that has a default, and no other" $ do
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
        [m] -> shortForm "TYPICALLY" "This one gave the section input `the rate` the standard value 3." sectionAdvice m
        other -> expectationFailure ("expected one error, got " <> show (length other))

    it "draws none of these for a type parameter with a default, which is an error of its own" $ do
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

    it "reports once for each field that has a default, naming the field and the record" $ do
      d <- check source
      d.ok `shouldBe` False
      map nameOf d.typically `shouldBe` ["colour", "rush"]
      map ownerOf d.typically `shouldBe` [Just "Paint", Just "Paint"]
      map (.site) d.typically `shouldBe` [TypicallyOnRecordField, TypicallyOnRecordField]
      map (covered source . (.range)) d.typically `shouldBe` [Just "TYPICALLY Red", Just "TYPICALLY FALSE"]

    it "says in four lines which field of which record" $ do
      d <- check source
      case messages d of
        [colour, rush] -> do
          shortForm "TYPICALLY" "This one gave the field `colour` of `Paint` the standard value Red." fieldAdvice colour
          shortForm "TYPICALLY" "This one gave the field `rush` of `Paint` the standard value FALSE." fieldAdvice rush
        other -> expectationFailure ("expected two errors, got " <> show (length other))

  describe "a payload field of an enum constructor" $ do
    let source = Text.unlines
          [ "DECLARE Shape IS ONE OF"
          , "  Circle HAS radius IS A NUMBER TYPICALLY 1"
          , "  Rect HAS width IS A NUMBER TYPICALLY 2"
          , "           height IS A NUMBER"
          , "  Dot"
          ]

    it "reports once for each payload field that has a default, naming the constructor" $ do
      d <- check source
      d.ok `shouldBe` False
      map nameOf d.typically `shouldBe` ["radius", "width"]
      map ownerOf d.typically `shouldBe` [Just "Circle", Just "Rect"]
      map (.site) d.typically `shouldBe` [TypicallyOnPayloadField, TypicallyOnPayloadField]
      map (covered source . (.range)) d.typically `shouldBe` [Just "TYPICALLY 1", Just "TYPICALLY 2"]

    it "says in four lines which field of which constructor" $ do
      d <- check source
      case messages d of
        [radius, width] -> do
          shortForm "TYPICALLY" "This one gave the field `radius` of `Circle` the standard value 1." fieldAdvice radius
          shortForm "TYPICALLY" "This one gave the field `width` of `Rect` the standard value 2." fieldAdvice width
        other -> expectationFailure ("expected two errors, got " <> show (length other))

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

    it "reports once for each use, as well as for the clauses it takes" $ do
      d <- check source
      d.ok `shouldBe` False
      length d.withal `shouldBe` 2
      map (rawNameToText . rawName . (.name)) d.withal `shouldBe` ["Paint", "Paint"]
      map (covered source . (.range)) d.withal `shouldBe` [Just "Paint WITHAL", Just "Paint WITHAL"]
      map nameOf d.typically `shouldBe` ["coats", "rush"]

    it "says in four lines which record it builds" $ do
      d <- check source
      case [ m | m <- messages d, "WITHAL has been removed" `Text.isPrefixOf` m ] of
        [w, _] -> shortForm "WITHAL" "This one built `Paint` from the standard value of every field." withalAdvice w
        other -> expectationFailure ("expected two WITHAL errors, got " <> show (length other))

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
      -- one of each site kind and a WITHAL: six errors
      length (messages d) `shouldBe` 6
      forM_ (messages d) \ m -> length (Text.lines m) `shouldSatisfy` (<= 4)

  describe "an ASSUME with a default" $ do
    it "draws the ASSUME warning, and the error for the clause as a site of its own" $ do
      d <- check "ASSUME rate IS A NUMBER TYPICALLY 0.2"
      d.ok `shouldBe` False
      map (.site) d.typically `shouldBe` [TypicallyOnAssume]
      map nameOf d.typically `shouldBe` ["rate"]
      d.withal `shouldBe` []
      map (.replacement) d.assume `shouldBe` [Just "GIVEN rate IS A NUMBER"]

    it "says to delete the clause, since a run never took it, and the line the warning offers leaves the TYPICALLY off" $ do
      d <- check "ASSUME rate IS A NUMBER TYPICALLY 0.2"
      case messages d of
        [m] -> shortForm "TYPICALLY" "This one gave the assumed term `rate` the standard value 0.2." assumeAdvice m
        other -> expectationFailure ("expected one error, got " <> show (length other))
      case [ Text.unlines (TC.prettyCheckError err) | MkCheckErrorWithContext err@(CheckWarning (DeprecatedAssume _)) _ <- d.everything ] of
        [m] -> m `shouldNotSatisfy` Text.isInfixOf "TYPICALLY 0.2"
        other -> expectationFailure ("expected one ASSUME warning, got " <> show (length other))

    it "does not report twice when a section GIVEN shares the ASSUME's name" $ do
      d <- check $ Text.unlines
        [ "§ `Rates`"
        , "    GIVEN income IS A NUMBER TYPICALLY 1"
        , ""
        , "ASSUME income IS A STRING TYPICALLY \"x\""
        ]
      map (.site) d.typically `shouldBe` [TypicallyOnSectionInput, TypicallyOnAssume]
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

    -- The API reports the importer's own diagnostics; a command that refuses an
    -- importer of a library that does not check (l4 run: import/module-has-errors)
    -- does so where it reads the imports, which this call does not.
    it "is not told of the import's clauses (the importer has none of its own)" $ do
      d <- checkIn vfs $ Text.unlines
        [ "IMPORT defs"
        , ""
        , "GIVETH A Paint"
        , "`some paint` MEANS Paint WITH coats IS 5"
        ]
      d.ok `shouldBe` True
      d.typically `shouldBe` []
      d.withal `shouldBe` []

    it "is told of its own WITHAL, and not of the clauses it takes from the import" $ do
      d <- checkIn vfs $ Text.unlines
        [ "IMPORT defs"
        , ""
        , "GIVETH A Paint"
        , "`stock paint` MEANS Paint WITHAL"
        ]
      d.ok `shouldBe` False
      length d.withal `shouldBe` 1
      d.typically `shouldBe` []

    it "is told of its own clauses, and of no others" $ do
      d <- checkIn vfs $ Text.unlines
        [ "IMPORT defs"
        , ""
        , "GIVEN limit IS A NUMBER TYPICALLY 9"
        , "GIVETH A NUMBER"
        , "capped MEANS limit"
        ]
      map nameOf d.typically `shouldBe` ["limit"]
