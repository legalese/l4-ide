{-# LANGUAGE OverloadedStrings #-}

-- | The web editor's query planner, the pure function its browser build
-- exports, run natively here: a rule that may refuse to answer is declined
-- with the one value core gives for such a rule, also when the refusal sits
-- in a definition the rule calls, where the ladder does not show it, and when
-- it sits in a library the file imports. The editor's drawing call, which the
-- browser build exports beside it, goes on drawing such a rule.
module QueryPlanWasmDeclineSpec (spec) where

import Test.Hspec

import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as KeyMap
import Data.Foldable (toList)
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Text

import qualified TestData

import L4.API (l4VisualizeByName)
import L4.Decision.EditorQueryPlan (l4QueryPlan)

-- | A helper that refuses for a person who is not insured, rules that read it,
-- a rule with a refusal of its own, a rule over a number, and a rule that
-- cannot refuse.
editorSource :: Text
editorSource = Text.unlines
  [ "GIVEN person IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`the person is insured` person MEANS"
  , "    IF person THEN TRUE"
  , "    ELSE REFUSE \"insurance is not modelled\""
  , ""
  , "GIVEN adult IS A BOOLEAN"
  , "      applicant IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "DECIDE covered IF adult AND `the person is insured` applicant"
  , ""
  , "GIVEN adult IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "DECIDE minor IF IF adult THEN FALSE ELSE REFUSE \"minors are not modelled\""
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "fee n MEANS IF n < 0 THEN REFUSE \"a negative fee is not modelled\" ELSE n"
  , ""
  , "GIVEN adult IS A BOOLEAN"
  , "      resident IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "DECIDE planned IF adult AND resident"
  ]

-- | A rule that reaches @YMD@, from the @daydate@ library the editor's file
-- imports, and the same rule with its date built by @Date@, which cannot
-- refuse. @YMD@ refuses a year that is not a whole number, a month that is
-- not a whole number from 1 to 12, and a day that the month does not have,
-- even though this rule calls it on a date that exists.
ymdSource :: Text
ymdSource = Text.unlines
  [ "IMPORT daydate"
  , ""
  , "GIVEN late IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "DECIDE overdueY IF late AND DATE_DAY (YMD 2026 7 28) EQUALS 28"
  , ""
  , "GIVEN late IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "DECIDE overdueByDate IF late AND DATE_DAY (Date 28 7 2026) EQUALS 28"
  ]

-- | What the planner answers for the rule of that name in the source, with no
-- input known.
planIn :: Text -> Text -> Maybe Aeson.Value
planIn source fn = planWith source fn "{}"

-- | The same, with these inputs known, as the JSON the editor sends.
planWith :: Text -> Text -> Text -> Maybe Aeson.Value
planWith source fn known = Aeson.decodeStrict' (Text.encodeUtf8 (l4QueryPlan source "file:///editor.l4" fn known))

-- | A rule over a number and two yes-or-no inputs.
spreadSource :: Text
spreadSource = Text.unlines
  [ "GIVEN n IS A NUMBER"
  , "      p IS A BOOLEAN"
  , "      q IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "DECIDE spread IF n > 3 OR (p AND q)"
  ]

-- | A rule that says nothing of a boat.
missingCaseSource :: Text
missingCaseSource = Text.unlines
  [ "DECLARE Kind IS ONE OF house, flat, boat"
  , ""
  , "GIVEN k IS A Kind"
  , "      t IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "DECIDE homely k t IF CONSIDER k WHEN house THEN TRUE, WHEN flat THEN t"
  ]

-- | What the editor's drawing call answers for the rule of that name in the
-- source, simplified as the editor asks for it.
drawIn :: Text -> Text -> Maybe Aeson.Value
drawIn source fn = Aeson.decodeStrict' (Text.encodeUtf8 (l4VisualizeByName source "file:///editor.l4" 1 fn True))

-- | What the planner answers for the rule of that name in 'editorSource'.
planFor :: Text -> Maybe Aeson.Value
planFor = planIn editorSource

-- | The decline for a rule, with its one reason.
declined :: Text -> Text -> Maybe Aeson.Value
declined rule reason = Just $ Aeson.object
  [ "error" Aeson..= ("No query plan for " <> rule <> ": it may refuse to answer, with the reason \"" <> reason <> "\".")
  , "kind" Aeson..= ("declined" :: Text)
  , "rule" Aeson..= rule
  , "reasons" Aeson..= [reason]
  ]

-- | The decline for a rule with three reasons, which the sentence joins with
-- a comma and an "or", as the REPL's does.
declinedThrice :: Text -> (Text, Text, Text) -> Maybe Aeson.Value
declinedThrice rule (r1, r2, r3) = Just $ Aeson.object
  [ "error" Aeson..= ("No query plan for " <> rule <> ": it may refuse to answer, with the reason \"" <> r1 <> "\", \"" <> r2 <> "\" or \"" <> r3 <> "\".")
  , "kind" Aeson..= ("declined" :: Text)
  , "rule" Aeson..= rule
  , "reasons" Aeson..= [r1, r2, r3]
  ]

-- | The three reasons of daydate's @YMD@, in the order the planner lists them.
ymdReasons :: (Text, Text, Text)
ymdReasons =
  ( "YMD: that month has no such day in that year"
  , "YMD: the month is not a whole number from 1 to 12"
  , "YMD: the year is not a whole number"
  )

spec :: Spec
spec = describe "the web editor's query planner, run natively" do
  it "declines a rule that may refuse through a definition it calls" do
    planFor "covered" `shouldBe` declined "covered" "insurance is not modelled"
  it "declines a rule with a REFUSE of its own" do
    planFor "minor" `shouldBe` declined "minor" "minors are not modelled"
  it "declines a rule over a number that may refuse" do
    planFor "fee" `shouldBe` declined "fee" "a negative fee is not modelled"
  it "plans a rule that cannot refuse" do
    case planFor "planned" of
      Just (Aeson.Object o) -> KeyMap.lookup "determined" o `shouldBe` Just Aeson.Null
      other -> expectationFailure ("not a plan: " <> show other)

  -- The rule writes each test once, and multiplied out it would have the test on @n@
  -- twice, each a question of its own (legalese/l4-ide#1640).
  -- Evaluation stops there with an error (legalese/l4-ide#1641).
  it "draws the case that a CONSIDER misses, and settles nothing there" do
    let noBoat = "L4 has no answer for this case: boat" :: Text
    case drawIn missingCaseSource "homely" of
      Just (Aeson.Object o)
        | Just (Aeson.Object f) <- KeyMap.lookup "funDecl" o
        , Just (Aeson.Array rs) <- KeyMap.lookup "refusals" f
        , [Aeson.Object r] <- toList rs ->
            KeyMap.lookup "reason" r `shouldBe` Just (Aeson.String noBoat)
      other -> expectationFailure ("no missing case: " <> show other)
    case planWith missingCaseSource "homely" "{\"k EQUALS house\": false, \"k EQUALS flat\": false}" of
      Just (Aeson.Object o) -> do
        KeyMap.lookup "determined" o `shouldBe` Just Aeson.Null
        KeyMap.lookup "stillNeeded" o `shouldBe` Just (Aeson.toJSON ([] :: [Text]))
        case KeyMap.lookup "refusal" o of
          Just (Aeson.Object r) -> KeyMap.lookup "reasons" r `shouldBe` Just (Aeson.toJSON [noBoat])
          other -> expectationFailure ("no refusal: " <> show other)
      other -> expectationFailure ("not a plan: " <> show other)
  it "asks no condition that can no longer matter" do
    case planWith spreadSource "spread" "{\"p\": false}" of
      Just (Aeson.Object o) -> do
        let labels = [l | Just (Aeson.Array xs) <- [KeyMap.lookup "stillNeeded" o], Aeson.Object x <- toList xs, Just (Aeson.String l) <- [KeyMap.lookup "label" x]]
        length labels `shouldBe` 1
        labels `shouldSatisfy` all ("n " `Text.isPrefixOf`)
      other -> expectationFailure ("not a plan: " <> show other)
  it "says so when the decision diagram of a rule is past the limit" do
    case planIn (TestData.badOrderJL4 40) "blowup" of
      Just (Aeson.Object o) -> do
        KeyMap.lookup "determined" o `shouldBe` Nothing
        case KeyMap.lookup "error" o of
          Just (Aeson.String e) -> e `shouldSatisfy` ("decision diagram past the limit" `Text.isInfixOf`)
          other -> expectationFailure ("no error: " <> show other)
      other -> expectationFailure ("not an answer: " <> show other)

  -- The refusals are in @daydate@, a library the file imports, not in the
  -- file, and the date the rule gives YMD is one that exists.
  describe "a rule that calls YMD from the daydate library" do
    it "declines it, with every reason YMD can refuse with" do
      planIn ymdSource "overdueY" `shouldBe` declinedThrice "overdueY" ymdReasons
    -- The control: the rule with its date built by Date is planned, so the
    -- decline above is YMD's and not the import's or the date's.
    it "plans the same rule written with Date" do
      case planIn ymdSource "overdueByDate" of
        Just (Aeson.Object o) -> do
          KeyMap.lookup "kind" o `shouldBe` Nothing
          KeyMap.lookup "determined" o `shouldBe` Just Aeson.Null
        other -> expectationFailure ("not a plan: " <> show other)

  -- Decided by Claude 2026-12-26, pending Meng's review: Meng's ruling is about
  -- the question list, not the picture. The planner declines a rule that may
  -- refuse, and the call that draws the editor's ladder goes on drawing it, so
  -- the editor shows the picture of such a rule and the reason it has no
  -- questions. The same holds for the service's two routes.
  describe "the editor's drawing of a rule the planner declines" do
    let drawn answer = case answer of
          Just (Aeson.Object o) -> do
            KeyMap.lookup "error" o `shouldBe` Nothing
            KeyMap.member "funDecl" o `shouldBe` True
          other -> expectationFailure ("not a ladder: " <> show other)
    it "draws the ladder of a rule that may refuse through a definition it calls" do
      planFor "covered" `shouldBe` declined "covered" "insurance is not modelled"
      drawn (drawIn editorSource "covered")
    it "draws the ladder of a rule with a REFUSE of its own" do
      planFor "minor" `shouldBe` declined "minor" "minors are not modelled"
      drawn (drawIn editorSource "minor")
    it "draws the ladder of a rule that calls YMD from the daydate library" do
      planIn ymdSource "overdueY" `shouldBe` declinedThrice "overdueY" ymdReasons
      drawn (drawIn ymdSource "overdueY")
