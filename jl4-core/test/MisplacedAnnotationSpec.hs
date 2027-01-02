{-# LANGUAGE OverloadedStrings #-}

-- | An @\@export@ or an @\@desc@ written inside a definition, where no part of
-- it takes the annotation (legalese/l4-ide#1747, @lint/misplaced-annotation@).
--
-- It was given to the next definition in silence: an @\@export@ between the
-- @GIVETH@ and the @DECIDE@ of one rule published the rule after it, which
-- nobody had marked, under the words for the first. Now it is dropped, with a
-- warning that says where it goes. These pin that nothing is published, that
-- the warning stands at the annotation, that following it publishes the rule
-- and silences the warning, and what keeps its annotation as before.
module MisplacedAnnotationSpec (spec) where

import Base

import qualified Base.Text as Text
import L4.API.VirtualFS (checkWithImports, emptyVFS)
import L4.Export (ExportedFunction (..), ExportedParam (..), getExportedFunctions)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.Parser (execProgramParser)
import L4.Parser.AnnotationWarning (annotationWarningCode, annotationWarningMessage, annotationWarningSpan)
import L4.Parser.ResolveAnnotation (Warning (..))
import L4.Parser.SrcSpan (SrcPos (..), SrcSpan (..))
import Test.Hspec

-- | The warnings about annotations that nothing takes: the line, and the words.
unused :: [Text] -> Either Text [(Int, [Text])]
unused ls =
  case execProgramParser (toNormalizedUri (Uri "file:///misplaced-annotation-spec")) (Text.unlines ls) of
    Left errs -> Left (Text.pack (show errs))
    Right (_, ws) -> Right
      [ (maybe 0 (.start.line) (annotationWarningSpan w), Text.lines (annotationWarningMessage w))
      | w@DescNotUsed {} <- ws
      ]

-- | The rules a file publishes: the name, the description, and the
-- description of each input.
published :: [Text] -> Either [Text] [(Text, Text, [(Text, Maybe Text)])]
published ls = do
  r <- checkWithImports emptyVFS (Text.unlines ls)
  pure
    [ (ef.exportName, ef.exportDescription, [ (p.paramName, p.paramDescription) | p <- ef.exportParams ])
    | ef <- getExportedFunctions r.tcdModule
    ]

-- | A rule without an annotation of its own, to stand below another.
follower :: [Text]
follower =
  [ ""
  , "GIVEN `the salary` IS A NUMBER"
  , "GIVETH A NUMBER"
  , "DECIDE `the internal margin` `the salary` IS `the salary` TIMES 3"
  ]

-- | The same under a heading of its own.
underAnotherHeading :: [Text]
underAnotherHeading = ["", "§ `Another part`"] <> follower

-- | Put a line after the first @n@ lines.
insertAfter :: Int -> Text -> [Text] -> [Text]
insertAfter n l ls = take n ls <> [l] <> drop n ls

-- | One way of writing a rule: what it is, its lines, after how many of them
-- the annotation stands, what the warning calls that place, and the word the
-- rule's own annotation goes above.
data Form = Form
  { what :: String
  , rule :: [Text]
  , after :: Int
  , place :: Text
  , above :: Text
  }

forms :: [Form]
forms =
  [ Form "between GIVEN and GIVETH" decided 1 "between the GIVEN and the GIVETH of" "GIVEN"
  , Form "between GIVETH and DECIDE" decided 2 "between the GIVETH and the DECIDE of" "GIVEN"
  , Form "between GIVETH and the name of a rule with MEANS" means 2 "between the GIVETH and the name of" "GIVEN"
  , Form "above the body" means 3 "inside" "GIVEN"
  , Form "between GIVETH and the name of a rule without GIVEN" ["GIVETH A NUMBER", "`the bonus` MEANS 10"] 1 "between the GIVETH and the name of" "GIVETH"
  , Form "between GIVES and the name" ["GIVES A NUMBER", "`the bonus` MEANS 10"] 1 "between the GIVES and the name of" "GIVES"
  , Form "between GIVETH and the first clause" clauses 2 "between the GIVETH and the first clause of" "GIVEN"
  ]
 where
  decided = ["GIVEN `the salary` IS A NUMBER", "GIVETH A NUMBER", "DECIDE `the bonus` `the salary` IS `the salary` TIMES 0.1"]
  means = ["GIVEN `the salary` IS A NUMBER", "GIVETH A NUMBER", "`the bonus` `the salary` MEANS", "  `the salary` TIMES 0.1"]
  clauses = ["GIVEN `the salary` IS A NUMBER", "GIVETH A NUMBER", "DECIDE `the bonus` 0 IS 0", "DECIDE `the bonus` other IS 10"]

spec :: Spec
spec = describe "an @export or @desc inside a definition that no part of it takes" $ do
  for_ forms \ f -> describe f.what $ do
    let export = "@export what an employee is paid on top"
        warned mark advice = Right [(f.after + 1, ["This " <> mark <> " is " <> f.place <> " `the bonus`, where it is not used.", advice, "Move it there, or remove it."])]

    for_ [("the next rule", follower), ("a rule under another heading", underAnotherHeading), ("nothing, at the end of the file", [])] \ (who, ending) ->
      it ("publishes neither the rule nor " <> who) $ do
        published (insertAfter f.after export f.rule <> ending) `shouldBe` Right []
        unused (insertAfter f.after export f.rule <> ending)
          `shouldBe` warned "@export" ("A rule takes its @export from above its " <> f.above <> " only.")

    it "draws the warning for an @desc too, which is not the next rule's" $ do
      let src = insertAfter f.after "@desc what an employee is paid on top" f.rule <> follower
      unused src `shouldBe` warned "@desc"
        ( "A rule takes its @desc from above its " <> f.above <> " only"
            <> (if f.above == "GIVEN" then ", and an input from above the input or from the end of its line" else "")
            <> "."
        )

    it "publishes the rule, without a warning, when it is moved as the warning says" $ do
      let src = export : f.rule <> follower
      unused src `shouldBe` Right []
      fmap (fmap (\ (n, d, _) -> (n, d))) (published src) `shouldBe` Right [("the bonus", "what an employee is paid on top")]

  describe "at the end of a rule's last line" $
    it "is not the next rule's, nor its input's" $ do
      let src = ["`the bonus` MEANS 10 @desc ten", "@export three times", "GIVEN `the salary` IS A NUMBER", "`the margin` `the salary` MEANS `the salary` TIMES 3"]
      unused src `shouldBe` Right [(1, ["This @desc is at the end of `the bonus`, where it is not used.", "A rule takes its @desc from above its name only.", "Move it there, or remove it."])]
      published src `shouldBe` Right [("the margin", "three times", [("the salary", Nothing)])]

  describe "above a rule, but far to its right" $ do
    it "is neither that rule's nor an indented rule's further down" $ do
      let src =
            [ "          @export the late fee"
            , "GIVEN days IS A NUMBER"
            , "GIVETH A NUMBER"
            , "`the late fee` days MEANS days TIMES 2"
            , ""
            , "§ `The office's own figures`"
            , ""
            , "  GIVETH A NUMBER"
            , "  `the internal margin` MEANS 9"
            ]
      unused src `shouldBe` Right [(1, ["This @export is above `the late fee`, but too far to the right, so it is not used.", "If it is for `the late fee`, begin it where the line below it begins.", "If not, move it to the one it is for, or remove it."])]
      published src `shouldBe` Right []

    it "is the first input's where it is lined up with it" $ do
      let src = ["          @desc the number of copies", "GIVEN     copies IS A NUMBER", "GIVETH A NUMBER", "`the copy fee` copies MEANS copies TIMES 2"]
      unused src `shouldBe` Right []
    it "gets other advice when it is not directly above" $
      unused ["`the fee` MEANS base", "  WHERE         @desc the base rate", "  base MEANS 3"]
        `shouldBe` Right [(2, ["This @desc is above `base`, but too far to the right and not directly above it, so it is not used.", "An @desc is for a rule, a type, an input or a field.", "Move it to the one it describes, or remove it."])]
    it "is the second of two rules' on one line where it stands above that one" $ do
      let src = ["                      @export above the second of two", "`the third` MEANS 3; `the fourth` MEANS 4"]
      unused src `shouldBe` Right []
      published src `shouldBe` Right [("the fourth", "above the second of two", [])]
    it "is the first one's where the second begins on a later line" $ do
      let src = ["       @export the fee", "fee MEANS", "  1; cost MEANS 2"]
      unused src `shouldBe` Right []
      published src `shouldBe` Right [("fee", "the fee", [])]

  describe "above what takes none" $
    for_ [("a directive", "#EVAL LET k BE 3 IN k"), ("a directive", "#EVAL 1 PLUS 1"), ("a heading", "§ `Another part`"), ("a heading", "§§ `Another part` AKA other")] \ (what, line) ->
      it (Text.unpack (what <> ", " <> line <> ", it is not the next rule's")) $ do
        let src = ["@export shows the margin", line] <> follower
        unused src `shouldBe` Right [(1, ["This @export is above " <> what <> ", where it is not used.", "An @export is for a rule, and goes above the rule's first line.", "Move it there, or remove it."])]
        published src `shouldBe` Right []

  describe "inside the last input of a heading's GIVEN" $
    it "is not the next rule's" $ do
      let src = ["§ `Pay`", "  GIVEN rates IS A LIST OF", "    @export the rates", "                     NUMBER", "", "`the pay` MEANS 2"]
      unused src `shouldBe` Right [(3, ["This @export is inside the GIVEN of a heading, where it is not used.", "An @export is for a rule, and goes above the rule's first line.", "Move it there, or remove it."])]
      published src `shouldBe` Right []

  describe "above a rule, with something else between them" $ do
    it "is not that rule's: above a heading's GIVEN, and too far to the right for it" $ do
      let src = ["§ `Pay`", "                    @export the rate", "  GIVEN rate IS A NUMBER", "", "            GIVETH A NUMBER", "            `the pay` MEANS rate TIMES 2"]
      unused src `shouldBe` Right [(2, ["This @export is above the GIVEN of a heading, where it is not used.", "An @export is for a rule, and goes above the rule's first line.", "Move it there, or remove it."])]
      published src `shouldBe` Right []
    it "is not that rule's: the same, with the rule on the line of that GIVEN" $ do
      let src = ["§ `Pay`", "                          @export the rate", "  GIVEN rate IS A NUMBER DECIDE pay IS rate TIMES 2"]
      fmap (map fst) (unused src) `shouldBe` Right [2]
      published src `shouldBe` Right []
    it "is not that rule's: on the line of a heading without a name" $ do
      let src = ["§ @export the figures of this part", "DECIDE fee IS 3"]
      unused src `shouldBe` Right [(1, ["This @export is above `fee`, but not on a line of its own directly above it, so it is not used.", "An @export is for a rule, and goes above the rule's first line.", "Move it there, or remove it."])]
      published src `shouldBe` Right []

  describe "directly above a rule" $
    it "is that rule's, with other annotations and comments before, beside and between" $ do
      let src = ["<<s 3>> @export the fee", "<<s 4>>", "{- a comment", "   of two lines -}", "-- and one line", "", "{- and -} `the fee` MEANS 3"]
      unused src `shouldBe` Right []
      published src `shouldBe` Right [("the fee", "the fee", [])]

  describe "on the line of a heading" $
    it "is not the next rule's, and the advice does not make it so" $ do
      let src = ["§ `The employer's figures` @export the employer's figures"] <> follower
      unused src `shouldBe` Right [(1, ["This @export is on the line of a heading, where it is not used.", "An @export is for a rule, and goes above the rule's first line.", "Move it there, or remove it."])]
      published src `shouldBe` Right []

  describe "around a LET" $ do
    it "on the line above a LET or a WHERE that begins a line is for the definition on that line" $
      unused ["`the fee` MEANS", "  @desc the base rate", "  -- three since 2020", "  LET base BE 3", "  IN base PLUS extra", "  @desc what is added", "  WHERE extra MEANS 1"] `shouldBe` Right []
    it "on the line above an IN LET or a THEN LET is for the definition on that line" $
      unused ["GIVEN late IS A BOOLEAN", "GIVETH A NUMBER", "`the fee` late MEANS", "  IF late", "  @desc the long rate", "  THEN LET long BE 5 IN long", "  @desc the short rate", "  ELSE LET short BE 2 IN short"] `shouldBe` Right []
    it "at the end of the line before it is not" $
      fmap (fmap (take 1 . snd)) (unused ["`the fee` MEANS @desc the fee", "  LET base BE 3", "  IN base"]) `shouldBe` Right [["This @desc is inside `the fee`, where it is not used."]]

  describe "around a WHERE" $ do
    let src mark1 mark2 = ["GIVEN x IS A NUMBER", "h x MEANS", "  helper x"] <> mark1 <> ["  WHERE"] <> mark2 <> ["    helper y MEANS y PLUS 1"] <> follower
    it "above the WHERE is not for the first definition in it" $
      fmap (fmap (take 1 . snd)) (unused (src ["  @desc adds one"] [])) `shouldBe` Right [["This @desc is inside `h`, where it is not used."]]
    it "above the definition in it is that definition's" $
      unused (src [] ["    @desc adds one"]) `shouldBe` Right []

  describe "in a DECLARE" $
    it "a value of a type takes no @desc, and the next rule does not take it" $ do
      let src = ["DECLARE Colour IS ONE OF", "  Red @desc like a rose", "  Green", "", "@export the margin", "GIVETH A NUMBER", "`the margin` MEANS 3"]
      unused src `shouldBe` Right
        [ ( 2
          , [ "This @desc is inside `Colour`, where it is not used."
            , "A type takes its @desc from above its DECLARE, a field from above the field or from the end of its last line, and a value takes none."
            , "Move it to the one it describes, or remove it."
            ]
          )
        ]
      published src `shouldBe` Right [("the margin", "the margin", [])]

  describe "the code" $
    it "is lint/misplaced-annotation" $
      case execProgramParser (toNormalizedUri (Uri "file:///misplaced-annotation-spec")) "c MEANS 3 @export three\n" of
        Right (_, ws) -> fmap annotationWarningCode ws `shouldBe` ["lint/misplaced-annotation"]
        Left errs -> expectationFailure (show errs)

  describe "what keeps its annotation" $ do
    it "an input, from the end of its line or from the line above it, the last one included" $ do
      let src =
            [ "@export the pay"
            , "GIVEN hours IS A NUMBER @desc the hours worked"
            , "      @desc the days worked"
            , "      days IS A NUMBER"
            , "      rate IS A NUMBER @desc the rate of pay"
            , "GIVETH A NUMBER"
            , "DECIDE pay hours days rate IS hours PLUS days PLUS rate"
            ]
      unused src `shouldBe` Right []
      published src `shouldBe` Right [("pay", "the pay", [("hours", Just "the hours worked"), ("days", Just "the days worked"), ("rate", Just "the rate of pay")])]

    it "an input of a GIVEN on the line of its heading" $ do
      let src = ["§ `Pay` GIVEN rate IS A NUMBER @desc the rate of pay", "", "@export the pay", "GIVETH A NUMBER", "DECIDE pay IS rate TIMES 2"]
      unused src `shouldBe` Right []
      published src `shouldBe` Right [("pay", "the pay", [("rate", Just "the rate of pay")])]

    it "the field of the second of two types on one line" $
      unused ["DECLARE A1 HAS x IS A NUMBER; DECLARE B1 HAS y IS A NUMBER @desc for y"] `shouldBe` Right []

    it "the first field, from the line above a HAS that begins a line" $
      unused ["DECLARE Person", "  @desc the age in years", "  HAS age IS A NUMBER"] `shouldBe` Right []

    it "the second of two rules on neighbouring lines, from the line between them" $ do
      let src = ["first MEANS 1", "@export the second", "second MEANS 2"]
      unused src `shouldBe` Right []
      fmap (fmap (\ (n, d, _) -> (n, d))) (published src) `shouldBe` Right [("second", "the second")]

    it "a rule marked @nonexhaustive above its GIVEN" $
      unused ["DECLARE Colour IS ONE OF Red, Green", "", "@nonexhaustive", "GIVEN c IS A Colour", "GIVETH A NUMBER", "DECIDE f c IS", "  CONSIDER c", "  WHEN Red THEN 1"]
        `shouldBe` Right []
