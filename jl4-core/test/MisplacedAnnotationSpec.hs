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
      unused ["`the fee` MEANS", "     @desc the base rate", "  LET base BE 3", "  IN base"]
        `shouldBe` Right [(2, ["This @desc is above `base`, but too far to the right and not directly above it, so it is not used.", "An @desc is for a rule, a type, an input or a field.", "Move it to the one it describes, or remove it."])]
    it "is the second of two rules' on one line where it stands above that one" $ do
      let src = ["                     @export above the second of two", "`the third` MEANS 3; `the fourth` MEANS 4"]
      unused src `shouldBe` Right []
      published src `shouldBe` Right [("the fourth", "above the second of two", [])]
    it "is never the second one's where that begins on a later line" $ do
      let src c = [Text.replicate c " " <> "@export the fee", "fee MEANS", "  1; cost MEANS 2"]
      unused (src 0) `shouldBe` Right []
      published (src 0) `shouldBe` Right [("fee", "the fee", [])]
      -- in the column of the second one, and further right
      for_ [5, 7] \ c -> do
        fmap (map (fmap (take 1))) (unused (src c)) `shouldBe` Right [(1, ["This @export is above `fee`, but too far to the right, so it is not used."])]
        published (src c) `shouldBe` Right []

  describe "above what takes none" $
    for_ [("a directive", "#EVAL LET k BE 3 IN k"), ("a directive", "#EVAL 1 PLUS 1"), ("a heading", "§ `Another part`"), ("a heading", "§§ `Another part` AKA other")] \ (what, line) ->
      it (Text.unpack (what <> ", " <> line <> ", it is not the next rule's")) $ do
        let src = ["@export shows the margin", line] <> follower
        unused src `shouldBe` Right [(1, ["This @export is above " <> what <> ", where it is not used.", "An @export is for a rule, and goes above the rule's first line.", "Move it there, or remove it."])]
        published src `shouldBe` Right []

  describe "inside the last input of a heading's GIVEN" $
    it "is not the next rule's" $ do
      let src = ["§ `Pay`", "  GIVEN rates IS A LIST OF", "    @export the rates", "                     NUMBER", "", "`the pay` MEANS 2"]
      unused src `shouldBe` Right [(3, ["This @export is inside the input `rates`, where it is not used.", "An @export is for a rule, and goes above the rule's first line.", "Move it there, or remove it."])]
      published src `shouldBe` Right []

  describe "above a rule, with something else between them" $ do
    it "is not that rule's: above a heading's GIVEN, and too far to the right for it" $ do
      let src = ["§ `Pay`", "                    @export the rate", "  GIVEN rate IS A NUMBER", "", "            GIVETH A NUMBER", "            `the pay` MEANS rate TIMES 2"]
      unused src `shouldBe` Right [(2, ["This @export is above the GIVEN of a heading, where it is not used.", "That GIVEN is indented more than the heading, so it is the heading's, and the rule begins below it.", "Move it to above the rule's first line, or remove it."])]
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

  describe "at an input" $ do
    let leave ls = ["@export the leave"] <> ls <> ["GIVETH A NUMBER", "`the leave` days weeks MEANS days PLUS weeks"]
        described = Right [("the leave", "the leave", [("days", Just "the days away"), ("weeks", Just "the weeks away")])]
        undescribed = Right [("the leave", "the leave", [("days", Nothing), ("weeks", Nothing)])]
    for_
      [ ("above each, where it begins", ["GIVEN @desc the days away", "      days IS A NUMBER", "      @desc the weeks away", "      weeks IS A NUMBER"])
      , ("above each, further left", ["GIVEN", "  @desc the days away", "      days IS A NUMBER", "  @desc the weeks away", "      weeks IS A NUMBER"])
      , ("at the end of each line", ["GIVEN days IS A NUMBER @desc the days away", "      weeks IS A NUMBER @desc the weeks away"])
      , ("after a comma at the end of the line", ["GIVEN days IS A NUMBER , @desc the days away", "      weeks IS A NUMBER @desc the weeks away"])
      , ("before a comma at the start of the next", ["GIVEN days  IS A NUMBER @desc the days away", "    , weeks IS A NUMBER @desc the weeks away"])
      , ("above the comma that the line begins with", ["GIVEN @desc the days away", "      days IS A NUMBER", "    @desc the weeks away", "    , weeks IS A NUMBER"])
      , ("above its name, on a line that begins with a comma", ["GIVEN @desc the days away", "      days IS A NUMBER", "      @desc the weeks away", "    , weeks IS A NUMBER"])
      , ("after the comma that the line begins with", ["GIVEN @desc the days away", "      days IS A NUMBER", "    , @desc the weeks away", "      weeks IS A NUMBER"])
      ] \ (what, ls) ->
      it (what <> ", it is that input's") $ do
        unused (leave ls) `shouldBe` Right []
        published (leave ls) `shouldBe` described

    it "is not the next one's where it is indented more: it was written for the one above" $ do
      let src = leave ["GIVEN days IS A NUMBER", "          @desc the days away", "      weeks IS A NUMBER", "          @desc the weeks away"]
      fmap (map (fmap (take 1))) (unused src) `shouldBe` Right [(3, ["This @desc is above the input `weeks`, but begins further right, so it is not used."]), (5, ["This @desc is between the GIVEN and the GIVETH of `the leave`, where it is not used."])]
      published src `shouldBe` undescribed

    it "is told that it begins too far to the right, above the first one too" $ do
      let src = leave ["GIVEN", "   @desc the days away", "  days IS A NUMBER", "  weeks IS A NUMBER"]
      unused src `shouldBe` Right [(3, ["This @desc is above the input `days`, but begins further right, so it is not used.", "If it is for `days`, begin it where `days` begins.", "If it is for the last input of the line above it, put it at the end of that line."])]
      published src `shouldBe` undescribed

    it "is the second one's exactly above it, on the line of the GIVEN as on any other" $ do
      let src = leave ["GIVEN", "  days IS A NUMBER", "  @desc the weeks away", "  weeks IS A NUMBER"]
          onOneLine = ["@export the leave", "                         @desc the weeks away", "GIVEN days IS A NUMBER , weeks IS A NUMBER", "GIVETH A NUMBER", "`the leave` days weeks MEANS days PLUS weeks"]
      for_ [src, onOneLine] \ text -> do
        unused text `shouldBe` Right []
        published text `shouldBe` Right [("the leave", "the leave", [("days", Nothing), ("weeks", Just "the weeks away")])]

    it "is not the next one's from inside the one before, where that ends on the next one's line" $ do
      let inside = leave ["GIVEN days", "      @desc the days away", "           IS A NUMBER, weeks IS A NUMBER"]
      unused inside `shouldBe` Right [(3, ["This @desc is inside the input `days`, where it is not used.", "If it is for `days`, put it on the line above, exactly where `days` begins, or, if nothing follows `days` on its last line, at the end of that line.", "If not, move it to the one it is for, or remove it."])]
      published inside `shouldBe` undescribed
      fmap (map (fmap (take 1))) (unused ["DECLARE Parcel HAS", "  weight", "    @desc the weight in kilos", "      IS A NUMBER, height IS A NUMBER"])
        `shouldBe` Right [(3, ["This @desc is inside the field `weight`, where it is not used."])]

    it "is the next one's exactly above it, also where the one before ends on that line" $ do
      let src = leave ["GIVEN", "  days IS A", "              @desc the weeks away", "      NUMBER, weeks IS A NUMBER"]
      unused src `shouldBe` Right []
      published src `shouldBe` Right [("the leave", "the leave", [("days", Nothing), ("weeks", Just "the weeks away")])]

    it "is the last one's at the end of a line, and the first one's only exactly above it" $ do
      let src ls = ["§ `Late fees`", ""] <> ls <> ["", "@export the fee", "GIVETH A NUMBER", "`the fee` MEANS days TIMES rate"]
          said ls = (unused (src ls), published (src ls))
      said ["  GIVEN days IS A NUMBER, rate IS A NUMBER @desc the words"] `shouldBe` (Right [], Right [("the fee", "the fee", [("days", Nothing), ("rate", Just "the words")])])
      said ["        @desc the words", "  GIVEN days IS A NUMBER, rate IS A NUMBER"] `shouldBe` (Right [], Right [("the fee", "the fee", [("days", Just "the words"), ("rate", Nothing)])])

    it "is said to be further right than the one it is nearest to" $
      fmap (map (fmap (take 1))) (unused (leave ["GIVEN", "  days IS A NUMBER, weeks IS A NUMBER", "                       @desc the hours", "  nights IS A NUMBER, hours IS A NUMBER"]))
        `shouldBe` Right [(4, ["This @desc is above the input `hours`, but begins further right, so it is not used."])]

    it "is said to be too far to the right for a computed field if it is an @export" $
      fmap (map (fmap (take 1))) (unused ["DECLARE Parcel HAS", "  weight IS A NUMBER", "    @export the total", "  total IS A NUMBER MEANS weight PLUS 1"])
        `shouldBe` Right [(3, ["This @export is above the field `total`, but begins further right, so it is not used."])]

    it "is not the first one's of a heading's GIVEN, unless it is exactly above it" $ do
      let src c = ["§ `Late fees`", "", Text.replicate c " " <> "@desc the fee for a late filing", "", "  GIVEN days IS A NUMBER", "", "  GIVETH A NUMBER", "  `the late fee` MEANS days TIMES 10", "", "@export whether it is late", "GIVETH A BOOLEAN", "`is late` MEANS days GREATER THAN 0"]
      for_ [0, 2, 20] \ c -> do
        unused (src c) `shouldBe` Right [(3, ["This @desc is above the GIVEN of a heading, where it is not used.", "That GIVEN is indented more than the heading, so it is the heading's, and the rule begins below it.", "If it is for the rule, move it to above the rule's first line. If it is for an input, begin it exactly where that input begins, or, if the input is the last on its line, put it at the end of the line."])]
        published (src c) `shouldBe` Right [("is late", "whether it is late", [("days", Nothing)])]
      unused (src 8) `shouldBe` Right []
      published (src 8) `shouldBe` Right [("is late", "whether it is late", [("days", Just "the fee for a late filing")])]

    it "is said to be too far to the right for the rule if it is an @export above the first one" $ do
      let src = ["      @export the pay", "GIVEN rate IS A NUMBER", "GIVETH A NUMBER", "`the pay` MEANS rate TIMES 2"]
      fmap (map (fmap (take 1))) (unused src) `shouldBe` Right [(1, ["This @export is above `the pay`, but too far to the right, so it is not used."])]
      published src `shouldBe` Right []

    it "is the last one's at the end of a line with two" $ do
      let src = leave ["GIVEN days IS A NUMBER, weeks IS A NUMBER @desc the weeks away"]
      unused src `shouldBe` Right []
      published src `shouldBe` Right [("the leave", "the leave", [("days", Nothing), ("weeks", Just "the weeks away")])]

    it "is not the next one's from inside the one before" $ do
      let src = ["§ `Pay`", "  GIVEN rates IS A LIST OF", "    @desc the rates, highest first", "                     NUMBER", "        hours IS A NUMBER", "", "@export the pay", "GIVETH A NUMBER", "`the pay` MEANS hours TIMES 2"]
      fmap (map fst) (unused src) `shouldBe` Right [3]
      published src `shouldBe` Right [("the pay", "the pay", [("hours", Nothing)])]

    it "is not its own after a rule on the same line" $ do
      let src = ["§ `Pay` GIVEN rate IS A NUMBER DECIDE pay IS rate TIMES 2 @desc the pay", "", "@export the cost", "DECIDE cost IS pay PLUS rate"]
      fmap (map (fmap (take 1))) (unused src) `shouldBe` Right [(1, ["This @desc is at the end of `pay`, where it is not used."])]
      published src `shouldBe` Right [("cost", "the cost", [("rate", Nothing)])]

    it "does not describe it if it is an @export" $ do
      let src = leave ["GIVEN days IS A NUMBER @export the days away", "      weeks IS A NUMBER @desc export duty"]
      unused src `shouldBe` Right [(2, ["This @export is at the input `days`, where it is not used.", "An @export is for a rule, and goes above the rule's first line.", "Move it there, or remove it."])]
      published src `shouldBe` Right [("the leave", "the leave", [("days", Nothing), ("weeks", Just "export duty")])]

    it "does not describe the first input of a heading's GIVEN if it is an @export above it" $ do
      let src = ["§ `Pay`", "@export the pay", "  GIVEN rate IS A NUMBER", "", "GIVETH A NUMBER", "`the pay` MEANS rate TIMES 2", "", "@export the cost", "`the cost` MEANS rate"]
      fmap (map (fmap (take 1))) (unused src) `shouldBe` Right [(2, ["This @export is above the GIVEN of a heading, where it is not used."])]
      published src `shouldBe` Right [("the cost", "the cost", [("rate", Nothing)])]

  -- It becomes a rule of its own, so an @export can publish it (legalese/l4-ide#1762).
  describe "at a computed field" $ do
    let order ls = ["DECLARE Order HAS", "  net IS A NUMBER"] <> ls
        tax = "  tax IS A NUMBER MEANS net TIMES 0.09"
        names = fmap (map (\ (name, words', _) -> (name, words'))) . published
        firstLines = fmap (map (fmap (take 1))) . unused
    it "publishes it from directly above it, and from the end of its line" $
      for_ [order ["  @export the tax", tax], order [tax <> " @export the tax"], order ["    @export the tax", "  , " <> Text.stripStart tax], ["DECLARE Order HAS net IS A NUMBER," <> tax <> " @export the tax"]] \ src -> do
        unused src `shouldBe` Right []
        names src `shouldBe` Right [("tax", "the tax")]
    it "does not publish it if it stands at the field beside it" $ do
      let src = ["DECLARE Person HAS", "  `birth year` IS A NUMBER", "  age IS A NUMBER MEANS 2027 MINUS `birth year`, height IS A NUMBER @export the height"]
      firstLines src `shouldBe` Right [(3, ["This @export is at the field `height`, where it is not used."])]
      names src `shouldBe` Right []
    it "does not publish it from inside the field above it" $ do
      let src = ["DECLARE Person HAS", "  years IS A LIST OF", "    @export the years of work", "               NUMBER", "  age IS A NUMBER MEANS 3"]
      firstLines src `shouldBe` Right [(3, ["This @export is inside the field `years`, where it is not used."])]
      names src `shouldBe` Right []
    it "publishes the last one from the end of a line with two, and not the one below from further right" $ do
      names (order [tax <> ", total IS A NUMBER MEANS net PLUS tax @export the total"]) `shouldBe` Right [("total", "the total")]
      let under = order [tax, "    @export the tax", "  total IS A NUMBER MEANS net PLUS tax"]
      firstLines under `shouldBe` Right [(4, ["This @export is above the field `total`, but begins further right, so it is not used."])]
      names under `shouldBe` Right []

  describe "at the end of the line that opens a list" $ do
    it "is the first definition's after a WHERE or a LET" $
      for_ [["`the fee` MEANS base", "  WHERE @desc the base rate", "    base MEANS 3"], ["`the fee` MEANS", "  LET @desc the base rate", "    base BE 3", "  IN base"]] \ src ->
        unused src `shouldBe` Right []

    it "is nobody's after a HAS: it is most likely about the type" $
      for_ [["DECLARE Parcel HAS @desc a parcel", "  weight IS A NUMBER"], ["DECLARE Parcel IS ONE OF", "  Box HAS @desc a box", "    weight IS A NUMBER"]] \ src ->
        fmap (map fst) (unused src) `shouldBe` Right [length src - 1]

  describe "below the last of several" $
    for_ [("field", ["DECLARE Goods HAS", "  weight IS A NUMBER"]), ("definition of a WHERE", ["`the fee` MEANS short", "  WHERE", "    short MEANS 1"])] \ (what, above) ->
      for_ [0, 4] \ more ->
        it ("is not what follows's, below a " <> what <> ", " <> show more <> " columns further right than it") $ do
          let column = maybe 0 (Text.length . Text.takeWhile (== ' ')) (listToMaybe (reverse above)) + more
              src = above <> [Text.replicate column " " <> "@desc words for the one above", "", "`the margin` MEANS 9"]
          unused src `shouldBe` Right [(length above + 1, ["This @desc is above `the margin`, but too far to the right, so it is not used.", "If it is for `the margin`, begin it where the line below it begins.", "If not, move it to the one it is for, or remove it."])]

  describe "below the last definition of a file" $
    it "gets the warning, whatever it was written for" $
      for_ [["ten MEANS 10", "@desc ten"], ["DECLARE Goods HAS", "  weight IS A NUMBER", "    @desc the weight in kilos"]] \ src ->
        unused src `shouldBe` Right [(length src, ["This @desc is below the last definition of the file, where it is not used.", "An @desc is for a rule, a type, an input or a field.", "Move it to the one it describes, or remove it."])]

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
