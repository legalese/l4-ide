{-# LANGUAGE OverloadedRecordDot #-}
-- | The Interview ('Ask.askRule'): a rule's inputs, and the fields of the records it
-- reads, asked one at a time by their types, in the order the query planner
-- says settles the rule soonest, until it is settled. Each answer is checked
-- by working the rule's conditions out with the values given.
module AskSpec (spec) where

import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.ByteString.Lazy.Char8 as BL
import Data.Foldable (for_, toList)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe, isJust, listToMaybe)
import qualified Data.Text as T
import qualified Data.Text.Encoding as T

import L4.API (l4VisualizeByName)
import qualified L4.Decision.Ask as Ask
import L4.Decision.QueryPlan (QueryChoice (..), QueryLane (..), QueryStop (..))
import L4.Decision.EditorQueryPlan (l4Ask)
import L4.Parser.SrcSpan (SrcPos (..))
import qualified L4.Viz.Ladder as CoreLadder
import qualified L4.Viz.VizExpr as V
import LSP.L4.Actions (askReply, askSourceOf, askedInputs, importsHaveErrors, vizConfigOf)
import qualified LSP.L4.Viz.Ladder as Ladder
import qualified LSP.L4.Viz.QueryPlan as VizQueryPlan

import CheckSource (checkSourceEvaluated)

import Test.Hspec

spec :: Spec
spec = describe "Interview" $ do
  (src, askJSON, editor) <- runIO do
    (ver, tc, cfg, env) <- checkSourceEvaluated [] "ask-loans" loans
    let source = askSourceOf cfg env tc
        -- the atomIds of the decision graph the language server sends
        drawn rule = case CoreLadder.findDecideByName source.module' rule of
          Nothing -> Left ("no rule " <> rule)
          Just d -> either (Left . Ladder.prettyPrintVizError) (Right . map snd . atomIdsOf . (.funDecl.body) . uncurry VizQueryPlan.annotateLadderWithAtomIds)
            (Ladder.doVisualize d (vizConfigOf ver tc False))
    pure (source, \ rule values -> askedInputs cfg env (MkSrcPos 0 0) rule values Map.empty tc, drawn)
  let ask rule values answers = either (fail . T.unpack) pure =<< Ask.askRule src rule (obj values) answers
      walk rule full = walkWith (.determined) src rule (obj full)

  it "asks the fields the rule reads, each by its type, and no record whole" $ do
    r <- ask allowed "{}" Map.empty
    r.determined `shouldBe` Nothing
    map shown r.open `shouldBe`
      [ "loan / the book is rare"
      , "loan / the borrower / membership"
      , "loan / the borrower / years of membership"
      , "loan / the borrower / holds a guest pass"
      ]
    map typeOf r.open `shouldBe`
      [ Just Ask.AskBoolean
      , Just (Ask.AskEnum ["student", "staff", "visitor"])
      , Just Ask.AskNumber
      , Just Ask.AskBoolean
      ]
    fmap shown r.next `shouldBe` Just "loan / the book is rare"

  it "stops as soon as what is given settles the rule" $ do
    walk allowed "{\"loan\": {\"the book is rare\": false}}"
      `shouldReturn` (["loan / the book is rare"], Just True)

  it "asks only what the case picked goes on to read" $ do
    walk allowed (borrower "\"membership\": \"student\", \"years of membership\": 3")
      `shouldReturn` (["loan / the book is rare", "loan / the borrower / membership", "loan / the borrower / years of membership"], Just False)
    walk allowed (borrower "\"membership\": \"visitor\", \"holds a guest pass\": true")
      `shouldReturn` (["loan / the book is rare", "loan / the borrower / membership", "loan / the borrower / holds a guest pass"], Just True)
    walk allowed (borrower "\"membership\": \"staff\"")
      `shouldReturn` (["loan / the book is rare", "loan / the borrower / membership"], Just True)

  it "reads dates, and a MAYBE given as none or as a value" $ do
    (asked, answer) <- walk late "{\"loan\": {\"the day it was renewed\": null, \"the day it was due\": \"2026-01-10\"}, \"the day of return\": \"2026-01-12\"}"
    take 1 asked `shouldBe` ["loan / the day it was renewed"]
    answer `shouldBe` Just True
    (asked', answer') <- walk late "{\"loan\": {\"the day it was renewed\": \"2026-01-01\", \"the day it was due\": \"2025-12-01\"}, \"the day of return\": \"2026-01-12\"}"
    answer' `shouldBe` Just False
    asked' `shouldNotContain` ["loan / the day it was due"]

  it "reads a DATETIME by the time zone of the file, or by its own" $ do
    let onTime sent = (.determined) <$> ask "`the book came back in time`" ("{\"the moment of return\": \"" <> sent <> "\"}") Map.empty
    onTime "2026-01-31T23:30:00" `shouldReturn` Just True
    onTime "2026-01-31T23:30:00Z" `shouldReturn` Just False
    onTime "2026-01-31 23:30:00 Europe/London" `shouldReturn` Just True

  it "asks a type whose cases have fields as a case and its fields" $ do
    r <- ask deposit "{}" Map.empty
    fmap typeOf r.next `shouldBe` Just (Just (Ask.AskVariant [("waived", []), ("paid", [("amount", Ask.AskNumber)])]))
    (.determined) <$> ask deposit "{\"deposit\": \"waived\"}" Map.empty `shouldReturn` Just True
    (.determined) <$> ask deposit "{\"deposit\": {\"paid\": {\"amount\": 25}}}" Map.empty `shouldReturn` Just True
    (.determined) <$> ask deposit "{\"deposit\": {\"paid\": {\"amount\": 10}}}" Map.empty `shouldReturn` Just False

  it "asks a condition no input gives as it is drawn, yes or no" $ do
    r <- ask readingRoom "{\"member\": {\"holds a guest pass\": true}}" Map.empty
    case r.next of
      Just (Ask.AskBox atomId label phrase) -> do
        phrase `shouldBe` Nothing
        label `shouldBe` "`the reading room is open`"
        r' <- ask readingRoom "{\"member\": {\"holds a guest pass\": true}}" (Map.singleton atomId True)
        r'.determined `shouldBe` Just True
      other -> expectationFailure ("expected the box, got " <> show other)
    (.determined) <$> ask readingRoom "{\"member\": {\"holds a guest pass\": false}}" Map.empty `shouldReturn` Just False

  it "asks a call of elem that no input gives with what its box says" $ do
    (ver, tc, cfg, env) <- checkSourceEvaluated [] "ask-weather" weather
    d <- maybe (fail "no rule") pure (CoreLadder.findDecideByName (askSourceOf cfg env tc).module' umbrella)
    (info, _) <- either (fail . T.unpack . Ladder.prettyPrintVizError) pure (Ladder.doVisualize d (vizConfigOf ver tc False))
    let drawn = [ p | V.And _ xs <- [info.funDecl.body], V.UBoolVar _ _ _ _ _ _ (Just p) <- xs ]
        ready = "{\"going out\": true}"
    map (.items) drawn `shouldBe` [Just ["\"rain\"", "\"snow\""]]
    r <- either (fail . T.unpack) pure =<< Ask.askRule (askSourceOf cfg env tc) umbrella (obj ready) Map.empty
    [ (label, phrase) | Just (Ask.AskBox _ label phrase) <- [r.next] ]
      `shouldBe` [ ("elem OF `the weather today`, `wet weather`", Just p) | p <- drawn ]
    -- and the same in the browser
    reply <- l4Ask weather "file:///ask-weather.l4" umbrella (T.pack ready) "{}"
    sent <- either fail pure (Aeson.eitherDecodeStrict (T.encodeUtf8 reply)) :: IO Aeson.Value
    (lookupKey "phrase" =<< lookupKey "next" sent) `shouldBe` listToMaybe (map Aeson.toJSON drawn)

  it "works the rule out from what is given, when that is enough" $ do
    r <- ask allowed "{\"loan\": {\"the book is rare\": false}}" Map.empty
    r.value `shouldBe` Just True
    r.next `shouldSatisfy` null

  it "says which value it cannot read" $ do
    r <- Ask.askRule src allowed (obj (borrower "\"membership\": \"teacher\"")) Map.empty
    either Just (const Nothing) r `shouldBe` Just "loan: the borrower: membership: cannot read \"teacher\" as Membership"

  describe "names the boxes it asks, and what the values settle, as the decision graph beside it does" $ do
    let named =
          [ (allowed, "{}")
          , (allowed, borrower "\"membership\": \"student\", \"years of membership\": 3")
          , (late, "{\"loan\": {\"the day it was renewed\": null, \"the day it was due\": \"2026-01-10\"}, \"the day of return\": \"2026-01-12\"}")
          , (deposit, "{\"deposit\": {\"paid\": {\"amount\": 25}}}")
          , (readingRoom, "{\"member\": {\"holds a guest pass\": true}}")
          ]
    it "in the editor" $
      for_ named \ (rule, values) -> do
        r <- ask rule values Map.empty
        drawn <- either (fail . T.unpack) pure (editor rule)
        idsUsed r `shouldSatisfy` all (`elem` drawn)
    it "in the browser" $
      for_ named \ (rule, values) -> do
        let uri = "file:///ask-loans.l4"
        ladder <- either fail pure (Aeson.eitherDecodeStrict (T.encodeUtf8 (l4VisualizeByName loans uri 1 rule False))) :: IO V.RenderAsLadderInfo
        reply <- l4Ask loans uri rule (T.pack values) "{}"
        r <- either fail pure (Aeson.eitherDecodeStrict (T.encodeUtf8 reply)) :: IO Aeson.Value
        idsUsedJSON r `shouldSatisfy` all (`elem` map snd (atomIdsOf ladder.funDecl.body))
    it "settling each box the values give, and each case" $ do
      r <- ask allowed (borrower "\"membership\": \"student\", \"years of membership\": 3") Map.empty
      -- the box of the book, the call of the years, and the three cases
      Map.size r.settled `shouldBe` 5

  it "says where evaluation stops for a case the rule leaves out" $ do
    r <- ask overnight "{\"member\": {\"membership\": \"visitor\"}}" Map.empty
    (r.determined, fmap shown r.next, map shown r.open) `shouldBe` (Nothing, Nothing, [])
    fmap (\ st -> (st.label, st.missing)) r.stops `shouldBe` Just ("member's membership", ["visitor"])
    (.stops) <$> ask overnight "{\"member\": {\"membership\": \"staff\"}}" Map.empty `shouldReturn` Nothing
    walk overnight "{\"member\": {\"membership\": \"student\", \"years of membership\": 3}}"
      `shouldReturn` (["member / membership", "member / years of membership"], Just True)

  it "says where evaluation stops in the browser too" $ do
    reply <- l4Ask loans "file:///ask-loans.l4" overnight "{\"member\": {\"membership\": \"visitor\"}}" "{}"
    r <- either fail pure (Aeson.eitherDecodeStrict (T.encodeUtf8 reply)) :: IO Aeson.Value
    let stops = lookupKey "stops" r
    (stops >>= lookupKey "label", stops >>= lookupKey "missing", lookupKey "open" r, lookupKey "determined" r)
      `shouldBe`
        ( Just (Aeson.String "member's membership")
        , Just (Aeson.toJSON ["visitor" :: T.Text])
        , Just (Aeson.toJSON ([] :: [Aeson.Value]))
        , Just Aeson.Null
        )

  it "is written in JSON as the editors read it" $ do
    r <- askJSON "the loan is allowed" mempty
    fmap (lookupKey "next") (either (const Nothing) Just r) `shouldBe` Just (Just (Aeson.object
      [ "kind" Aeson..= ("input" :: T.Text)
      , "path" Aeson..= (["loan", "the book is rare"] :: [T.Text])
      , "label" Aeson..= ("loan's `the book is rare`" :: T.Text)
      , "type" Aeson..= Aeson.object ["kind" Aeson..= ("boolean" :: T.Text)]
      ]))

  -- A file whose import has errors still has an evaluation environment, built
  -- without that import, and the Interview used to work the rule out in it: it
  -- asked about a function of the broken module as a yes-or-no question, and
  -- settled the rule from the answer (the QA run of 2026-12-17). Such a file
  -- is not evaluated, so the Interview asks nothing and says why, with the
  -- sentence the decision graph gives ('importsHaveErrors'). The same rule
  -- over a module that checks is worked out.
  it "asks nothing about a rule in a file whose import has errors, and says why, as the decision graph does" $ do
    let claim lib = T.unlines
          [ "IMPORT " <> lib
          , ""
          , "GIVEN `years of residence` IS A NUMBER"
          , "      age IS A NUMBER"
          , "GIVETH A BOOLEAN"
          , "DECIDE `may claim` IF `years of residence` AT LEAST 10 AND `is pensioner` age"
          ]
        benefits pensionAge = T.unlines
          [ "GIVEN age IS A NUMBER"
          , "GIVETH A BOOLEAN"
          , "DECIDE `is pensioner` age IF age AT LEAST " <> pensionAge
          ]
        reply lib pensionAge = do
          (_, tc, cfg, env) <- checkSourceEvaluated [(T.unpack lib, benefits pensionAge)] ("ask-claim-" <> T.unpack lib) (claim lib)
          fmap (lookupKey "determined") <$>
            askReply cfg env (MkSrcPos 0 0) "`may claim`" (obj "{\"years of residence\": 12, \"age\": 70}") Map.empty tc
    reply "askbrokenbenefits" "\"sixty-five\"" `shouldReturn` Left importsHaveErrors
    reply "asksoundbenefits" "65" `shouldReturn` Right (Just (Aeson.Bool True))

  -- A field of a record that takes a type is asked, and its answer read, by the
  -- type the input gives, and not by the parameter the field is declared with.
  it "asks a field of a record that takes a type by the type it is given" $ do
    (_, tc, cfg, env) <- checkSourceEvaluated [] "ask-sealed" $ T.unlines
      [ "DECLARE Sealed OF a HAS content IS AN a"
      , ""
      , "GIVEN `the letter` IS A Sealed OF DATE"
      , "GIVETH A NUMBER"
      , "`the year of the letter` MEANS DATE_YEAR (`the letter`'s content)"
      ]
    let ask' values = either (fail . T.unpack) pure =<< Ask.askRule (askSourceOf cfg env tc) "`the year of the letter`" (obj values) Map.empty
    asked <- ask' "{}"
    (fmap shown asked.next, typeOf =<< asked.next) `shouldBe` (Just "the letter / content", Just Ask.AskDate)
    (.result) <$> ask' "{\"the letter\": {\"content\": \"2020-01-15\"}}" `shouldReturn` Just (Aeson.Number 2020)

  -- A rule that works out a value has no decision graph. It is worked out
  -- with what is given; while evaluation stops at an input not given, the
  -- query plan of the rule drawn as "is the value worked out" says which
  -- input to ask next, until evaluation stops at none.
  describe "a rule that works out a value, not yes or no" $ do
    fineSrc <- runIO do
      (_, tc, cfg, env) <- checkSourceEvaluated [] "ask-fines" fines
      pure (askSourceOf cfg env tc)
    let askFine rule values = either (fail . T.unpack) pure =<< Ask.askRule fineSrc rule (obj values) Map.empty
        walkFine rule full = walkWith (.result) fineSrc rule (obj full)
        member kind = "{\"loan\": {\"the borrower\": {\"membership\": \"" <> kind <> "\"}, \"days late\": 3, \"the day it was due\": \"2026-01-10\"}}"

    it "asks what the rule reads, in the order it reads it, for the case given, and ends with the value" $ do
      walkFine fine (member "staff")
        `shouldReturn` (["loan / the borrower / membership"], Just (Aeson.Number 0))
      walkFine fine (member "student")
        `shouldReturn` (["loan / the borrower / membership", "loan / days late"], Just (Aeson.Number 3))
      walkFine fine (member "visitor")
        `shouldReturn` (["loan / the borrower / membership", "loan / days late"], Just (Aeson.Number 15))

    it "has no decision graph, and counts the inputs that still matter, not given yet" $ do
      r <- askFine fine "{}"
      (r.graph, r.determined, r.result, r.estimate) `shouldBe` (False, Nothing, Nothing, False)
      fmap shown r.next `shouldBe` Just "loan / the borrower / membership"
      map shown r.open `shouldBe` ["loan / the borrower / membership", "loan / days late"]
      map typeOf r.open `shouldBe` [Just (Ask.AskEnum ["student", "staff", "visitor"]), Just Ask.AskNumber]

    it "asks first the input that settles the value soonest, not the one the rule reads first" $ do
      let fees rare staff = "{\"the book is rare\": " <> rare <> ", \"the borrower is staff\": " <> staff <> ", \"the rare book fee\": 50, \"the staff fee\": 20}"
      r <- askFine fee "{}"
      (fmap shown r.next, map shown r.open, r.estimate)
        `shouldBe` (Just "the borrower is staff", ["the borrower is staff", "the book is rare", "the rare book fee", "the staff fee"], False)
      -- the rule reads whether the book is rare first, but once the borrower
      -- is not staff, it does not matter
      walkFine fee (fees "true" "false") `shouldReturn` (["the borrower is staff"], Just (Aeson.Number 0))
      walkFine fee (fees "true" "true")
        `shouldReturn` (["the borrower is staff", "the book is rare", "the rare book fee"], Just (Aeson.Number 50))
      walkFine fee (fees "false" "true")
        `shouldReturn` (["the borrower is staff", "the book is rare", "the staff fee"], Just (Aeson.Number 20))

    it "reads through a call of another rule to the fields it reads, and no others" $ do
      r <- askFine fineForTheLoan "{}"
      (map shown r.open, r.estimate) `shouldBe` (["loan / the borrower / membership", "loan / days late"], False)
      walkFine fineForTheLoan (member "visitor")
        `shouldReturn` (["loan / the borrower / membership", "loan / days late"], Just (Aeson.Number 6))

    -- A computed field is no input: what it reads is.
    it "asks the fields a computed field reads, never the computed field, in a yes or no rule too" $ do
      r <- askFine balance "{}"
      map shown r.open `shouldBe` ["deposit / the amount", "deposit / the rate"]
      walkFine balance "{\"deposit\": {\"the amount\": 200, \"the rate\": 5}}"
        `shouldReturn` (["deposit / the amount", "deposit / the rate"], Just (Aeson.Number 210))
      walkWith (.determined) fineSrc large (obj "{\"deposit\": {\"the amount\": 990, \"the rate\": 2}}")
        `shouldReturn` (["deposit / the amount", "deposit / the rate"], Just True)

    -- The only clause of a rule may not match: the input it matches is asked
    -- like any other, and a value it does not match is why there is none.
    it "asks what the only clause matches, and says when it does not match" $ do
      (asked, value) <- walkFine redShelf "{\"shelf\": \"red\", \"books\": 4}"
      (List.sort asked, value) `shouldBe` (["books", "shelf"], Just (Aeson.Number 8))
      r <- askFine redShelf "{\"shelf\": \"green\"}"
      (r.result, fmap shown r.next) `shouldBe` (Nothing, Nothing)
      r.fails `shouldSatisfy` isJust

    it "gives a record as an object of its fields, asking each field it holds" $ do
      walkFine charge (member "student")
        `shouldReturn`
          ( ["loan / days late", "loan / the day it was due"]
          , Just (Aeson.object ["amount" Aeson..= (3 :: Int), "the day it was due" Aeson..= ("2026-01-10" :: T.Text)])
          )

    it "gives none, of a MAYBE, as an answer" $ do
      (.result) <$> askFine discount "{\"member\": {\"years of membership\": 2}}" `shouldReturn` Just Aeson.Null
      (.result) <$> askFine discount "{\"member\": {\"years of membership\": 7}}" `shouldReturn` Just (Aeson.Number 10)

    it "says why it cannot be worked out with the values given" $ do
      r <- askFine perBook "{\"days late\": 3, \"books\": 0}"
      (r.result, fmap shown r.next) `shouldBe` (Nothing, Nothing)
      r.fails `shouldSatisfy` maybe False ("Division by zero" `T.isPrefixOf`)

    it "asks nothing about an ASSUME of the file, which no input gives" $ do
      r <- askFine atRate "{\"days late\": 3}"
      (fmap shown r.next, map shown r.open, r.result, r.fails) `shouldBe` (Nothing, [], Nothing, Nothing)

    it "says which value it cannot read" $ do
      r <- Ask.askRule fineSrc fine (obj "{\"loan\": {\"the borrower\": {\"membership\": \"teacher\"}}}") Map.empty
      either Just (const Nothing) r `shouldBe` Just "loan: the borrower: membership: cannot read \"teacher\" as Membership"
      long <- Ask.askRule fineSrc fine (obj "{\"loan\": {\"days late\": 1e999999999}}") Map.empty
      either Just (const Nothing) long `shouldBe` Just "loan: days late: Expected a number with at most 1024 zeros or decimal places when written out in full, but got: 1.0e999999999"

    it "is written in JSON as the editors read it, in the browser as in the editor" $ do
      reply <- l4Ask fines "file:///ask-fines.l4" fine (T.pack (member "staff")) "{}"
      r <- either fail pure (Aeson.eitherDecodeStrict (T.encodeUtf8 reply)) :: IO Aeson.Value
      (lookupKey "result" r, lookupKey "graph" r, lookupKey "determined" r, lookupKey "fails" r)
        `shouldBe` (Just (Aeson.object ["value" Aeson..= (0 :: Int)]), Just (Aeson.Bool False), Just Aeson.Null, Just Aeson.Null)

  describe "a rule that may REFUSE" $ do
    coverSrc <- runIO $ (\ (_, tc, cfg, env) -> askSourceOf cfg env tc) <$> checkSourceEvaluated [] "ask-cover" cover
    let askCover rule values = either (fail . T.unpack) pure =<< Ask.askRule coverSrc rule (obj values) Map.empty
        minorRefused = Just "the insurance of a minor is not modelled"

    it "is asked as any other, until it is settled" $ do
      walk' coverSrc paidOut "{\"minor\": false, \"premium paid\": true, \"days\": 10}"
        `shouldReturn` (["minor", "premium paid", "days"], Just (Right True))
      walk' coverSrc paidOut "{\"minor\": false, \"premium paid\": false}"
        `shouldReturn` (["minor", "premium paid"], Just (Right False))

    it "ends at the REFUSE, with its reason, once what is given leads to it" $ do
      r <- askCover paidOut "{\"minor\": true}"
      (r.refuses, r.determined, fmap shown r.next, length r.open) `shouldBe` (minorRefused, Nothing, Nothing, 0)

    it "never asks whether the REFUSE holds" $ do
      r <- askCover paidOut "{}"
      map shown r.open `shouldBe` ["minor", "premium paid", "days"]

    it "is not settled by a part that comes after one that may REFUSE" $ do
      r <- askCover "`checked first`" "{\"premium paid\": true}"
      (r.determined, fmap shown r.next) `shouldBe` (Nothing, Just "minor")
      (.determined) <$> askCover "`checked last`" "{\"premium paid\": true}" `shouldReturn` Just True

    it "says so of a rule that works out a value too" $ do
      r <- askCover "`the premium`" "{\"minor\": true}"
      (r.refuses, r.fails, r.result) `shouldBe` (minorRefused, Nothing, Nothing)
      r' <- askCover "`the premium`" "{\"minor\": false, \"days\": 3}"
      (r'.refuses, r'.result) `shouldBe` (Nothing, Just (Aeson.toJSON (6 :: Int)))

    it "ends, whatever is answered, at what the rule gives for those answers" $
      for_ [paidOut, "`checked first`", "`checked last`", "`checked in a call`"] \ rule ->
        for_ [ (m, p, d) | m <- [False, True], p <- [False, True], d <- [10, 40 :: Int] ] \ (m, p, d) -> do
          let given = Aeson.object ["minor" Aeson..= m, "premium paid" Aeson..= p, "days" Aeson..= d]
              answers = case given of Aeson.Object o -> o; _ -> KeyMap.empty
          whole <- either (fail . T.unpack) pure =<< Ask.askRule coverSrc rule answers Map.empty
          (_, end) <- walkWith outcomeOf coverSrc rule answers
          (rule, m, p, d, end) `shouldBe` (rule, m, p, d, outcomeOf whole)
          end `shouldSatisfy` isJust

    it "is asked in the browser too" $ do
      reply <- l4Ask cover "file:///ask-cover.l4" paidOut "{\"minor\": true}" "{}"
      r <- either fail pure (Aeson.eitherDecodeStrict (T.encodeUtf8 reply)) :: IO Aeson.Value
      (lookupKey "refuses" r, lookupKey "determined" r, lookupKey "kind" r) `shouldBe` (Aeson.String <$> minorRefused, Just Aeson.Null, Nothing)
  where
    paidOut = "`the cover is paid out`"
    outcomeOf r = maybe (Right <$> r.determined) (Just . Left) r.refuses
    walk' source rule = walkWith outcomeOf source rule . obj
    allowed = "`the loan is allowed`"
    late = "`the book came back late`"
    deposit = "`the deposit is enough`"
    readingRoom = "`may use the reading room`"
    umbrella = "`takes an umbrella`"
    overnight = "`may borrow overnight`"
    fine = "`the fine`"
    charge = "`the charge`"
    discount = "`the discount`"
    perBook = "`the fine per book`"
    atRate = "`the fine at the daily rate`"
    fee = "`the fee`"
    fineForTheLoan = "`the fine for the loan`"
    balance = "`the balance of the deposit`"
    large = "`the deposit is large`"
    redShelf = "`the red shelf fee`"
    borrower fields ="{\"loan\": {\"the book is rare\": true, \"the borrower\": {" <> fields <> "}}}"
    lookupKey k = \case
      Aeson.Object o -> KeyMap.lookup (Key.fromText k) o
      _ -> Nothing

-- | The atomIds a reply names: of what it settles, and of the boxes and
-- cases it asks about.
idsUsed :: Ask.AskReply -> [T.Text]
idsUsed r = Map.keys r.settled <> concatMap ofQuestion r.open
  where
    ofQuestion = \case
      Ask.AskBox a _ _ -> [a]
      Ask.AskChoice c -> map (.atomId) c.lanes
      Ask.AskInput {} -> []

-- | A rule that looks up what no input gives in a list that has a name.
weather :: T.Text
weather = T.unlines
  [ "IMPORT prelude"
  , ""
  , "ASSUME `the weather today` IS A STRING"
  , ""
  , "GIVETH A LIST OF STRING"
  , "DECIDE `wet weather` IS LIST \"rain\", \"snow\""
  , ""
  , "GIVEN `going out` IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "DECIDE `takes an umbrella` IF `going out` AND elem `the weather today` `wet weather`"
  ]

-- | 'idsUsed', of a reply as the browser reads it.
idsUsedJSON :: Aeson.Value -> [T.Text]
idsUsedJSON = \case
  Aeson.Object o ->
    [ Key.toText k | Just (Aeson.Object m) <- [KeyMap.lookup "settled" o], k <- KeyMap.keys m ]
      <> [ a | Just (Aeson.Array qs) <- [KeyMap.lookup "open" o], Aeson.Object q <- toList qs, Just (Aeson.String a) <- [KeyMap.lookup "atomId" q] ]
      <> [ a | Just (Aeson.Array qs) <- [KeyMap.lookup "open" o], Aeson.Object q <- toList qs
             , Just (Aeson.Object c) <- [KeyMap.lookup "choice" q], Just (Aeson.Array ls) <- [KeyMap.lookup "lanes" c]
             , Aeson.Object l <- toList ls, Just (Aeson.String a) <- [KeyMap.lookup "atomId" l] ]
  _ -> []

-- | Each atom of a ladder, by its label, with its atomId: boxes, calls and the
-- cases of a CONSIDER.
atomIdsOf :: V.IRExpr -> [(T.Text, T.Text)]
atomIdsOf = List.sort . go
  where
    go = \case
      V.And _ xs -> concatMap go xs
      V.Or _ xs -> concatMap go xs
      V.Not _ x -> go x
      V.UBoolVar _ n _ _ a _ _ -> [(n.label, a)]
      V.App _ n xs a _ -> (n.label, a) : concatMap go xs
      V.Consider _ _ arms _ -> concat
        [ [ (n.label, a) | Just n <- [arm.name], Just a <- [arm.atomId] ]
          <> (case arm.guard of V.ConditionGuard c -> go c; _ -> [])
          <> go arm.body
        | arm <- arms ]
      _ -> []

obj :: String -> Aeson.Object
obj = fromMaybe KeyMap.empty . Aeson.decode . BL.pack

shown :: Ask.AskQuestion -> T.Text
shown = \case
  Ask.AskInput path _ _ -> T.intercalate " / " path
  Ask.AskBox _ label _ -> "box: " <> label
  Ask.AskChoice _ -> "choice"

typeOf :: Ask.AskQuestion -> Maybe Ask.AskType
typeOf = \case
  Ask.AskInput _ _ ty -> Just ty
  _ -> Nothing

-- | Ask until the rule is settled, answering each input asked from these
-- values: the inputs asked, in order, and the answer (as this reads it off
-- the reply: yes or no, or the value a rule works out).
walkWith :: (Ask.AskReply -> Maybe a) -> Ask.AskSource -> T.Text -> Aeson.Object -> IO ([T.Text], Maybe a)
walkWith answerOf src rule full = go KeyMap.empty []
  where
    go given asked = do
      r <- either (fail . T.unpack) pure =<< Ask.askRule src rule given Map.empty
      case (answerOf r, r.next) of
        (Just b, _) -> pure (reverse asked, Just b)
        (Nothing, Just q@(Ask.AskInput path _ _)) | length asked < 20 ->
          go (copyPath full given path) (shown q : asked)
        _ -> pure (reverse asked, Nothing)

-- | The value at a path of the full values, copied into those given; a none
-- on the way is copied in its place.
copyPath :: Aeson.Object -> Aeson.Object -> [T.Text] -> Aeson.Object
copyPath full given = \case
  [] -> given
  k : rest -> case KeyMap.lookup (Key.fromText k) full of
    Nothing -> given
    Just (Aeson.Object fo) | not (null rest) ->
      let inner = case KeyMap.lookup (Key.fromText k) given of
            Just (Aeson.Object o) -> o
            _ -> KeyMap.empty
      in KeyMap.insert (Key.fromText k) (Aeson.Object (copyPath fo inner rest)) given
    Just v -> KeyMap.insert (Key.fromText k) v given

-- | An insurance that is not worked out for a minor.
cover :: T.Text
cover = T.unlines
  [ "GIVEN minor IS A BOOLEAN"
  , "      `premium paid` IS A BOOLEAN"
  , "      days IS A NUMBER"
  , "GIVETH A BOOLEAN"
  , "`the cover is paid out` minor `premium paid` days MEANS"
  , "    IF minor"
  , "    THEN REFUSE \"the insurance of a minor is not modelled\""
  , "    ELSE `premium paid` AND days AT MOST 30"
  , ""
  , "GIVEN minor IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`of age` minor MEANS"
  , "    IF minor THEN REFUSE \"the insurance of a minor is not modelled\" ELSE TRUE"
  , ""
  , "GIVEN minor IS A BOOLEAN"
  , "      `premium paid` IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`checked first` minor `premium paid` MEANS"
  , "    (IF minor THEN REFUSE \"the insurance of a minor is not modelled\" ELSE FALSE) OR `premium paid`"
  , ""
  , "GIVEN minor IS A BOOLEAN"
  , "      `premium paid` IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`checked last` minor `premium paid` MEANS"
  , "    `premium paid` OR `of age` minor"
  , ""
  , "GIVEN minor IS A BOOLEAN"
  , "      `premium paid` IS A BOOLEAN"
  , "      days IS A NUMBER"
  , "GIVETH A BOOLEAN"
  , "`checked in a call` minor `premium paid` days MEANS"
  , "    (days AT MOST 30 OR `premium paid`) AND `of age` minor"
  , ""
  , "GIVEN minor IS A BOOLEAN"
  , "      days IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`the premium` minor days MEANS"
  , "    IF minor THEN REFUSE \"the insurance of a minor is not modelled\" ELSE days TIMES 2"
  ]

-- | Loans of a library's books.
loans :: T.Text
loans = T.unlines
  [ "IMPORT prelude"
  , ""
  , "DECLARE Membership IS ONE OF"
  , "    student"
  , "    staff"
  , "    visitor"
  , ""
  , "DECLARE Member HAS"
  , "    membership IS A Membership"
  , "    `years of membership` IS A NUMBER"
  , "    `holds a guest pass` IS A BOOLEAN"
  , ""
  , "DECLARE Loan HAS"
  , "    `the borrower` IS A Member"
  , "    `the book is rare` IS A BOOLEAN"
  , "    `the day it was due` IS A DATE"
  , "    `the day it was renewed` IS A MAYBE DATE"
  , ""
  , "DECLARE Deposit IS ONE OF"
  , "    waived"
  , "    paid HAS amount IS A NUMBER"
  , ""
  , "ASSUME `the reading room is open` IS A BOOLEAN"
  , ""
  , "GIVEN member IS A Member"
  , "GIVETH A BOOLEAN"
  , "`is a long-standing member` member MEANS"
  , "    member's `years of membership` AT LEAST 5"
  , ""
  , "GIVEN loan IS A Loan"
  , "GIVETH A BOOLEAN"
  , "`the loan is allowed` loan MEANS"
  , "        NOT loan's `the book is rare`"
  , "    OR  CONSIDER loan's `the borrower`'s membership"
  , "            WHEN staff THEN TRUE"
  , "            WHEN student THEN `is a long-standing member` (loan's `the borrower`)"
  , "            OTHERWISE loan's `the borrower`'s `holds a guest pass`"
  , ""
  , "GIVEN loan IS A Loan"
  , "      `the day of return` IS A DATE"
  , "GIVETH A BOOLEAN"
  , "`the book came back late` loan `the day of return` MEANS"
  , "    CONSIDER loan's `the day it was renewed`"
  , "        WHEN NOTHING THEN DATE_SERIAL `the day of return` GREATER THAN DATE_SERIAL (loan's `the day it was due`)"
  , "        WHEN JUST renewed THEN DATE_SERIAL `the day of return` GREATER THAN DATE_SERIAL renewed PLUS 21"
  , ""
  , "GIVEN deposit IS A Deposit"
  , "GIVETH A BOOLEAN"
  , "`the deposit is enough` deposit MEANS"
  , "    CONSIDER deposit"
  , "        WHEN waived THEN TRUE"
  , "        WHEN paid amount THEN amount AT LEAST 20"
  , ""
  , "TIMEZONE IS \"Asia/Singapore\""
  , ""
  , "GIVEN `the moment of return` IS A DATETIME"
  , "GIVETH A BOOLEAN"
  , "`the book came back in time` `the moment of return` MEANS"
  , "    DATE_SERIAL (DATETIME_DATE `the moment of return`) AT MOST DATE_SERIAL (DATE_FROM_DMY 31 1 2026)"
  , ""
  , "GIVEN member IS A Member"
  , "GIVETH A BOOLEAN"
  , "`may use the reading room` member MEANS"
  , "        member's `holds a guest pass`"
  , "    AND `the reading room is open`"
  , ""
  , "GIVEN member IS A Member"
  , "GIVETH A BOOLEAN"
  , "`may borrow overnight` member MEANS"
  , "    CONSIDER member's membership"
  , "        WHEN staff THEN TRUE"
  , "        WHEN student THEN member's `years of membership` AT LEAST 2"
  ]

-- | Fines for books returned late: rules that work out a value, not yes or no.
fines :: T.Text
fines = T.unlines
  [ "IMPORT prelude"
  , ""
  , "DECLARE Membership IS ONE OF"
  , "    student"
  , "    staff"
  , "    visitor"
  , ""
  , "DECLARE Member HAS"
  , "    membership IS A Membership"
  , "    `years of membership` IS A NUMBER"
  , ""
  , "DECLARE Loan HAS"
  , "    `the borrower` IS A Member"
  , "    `days late` IS A NUMBER"
  , "    `the day it was due` IS A DATE"
  , ""
  , "DECLARE Charge HAS"
  , "    amount IS A NUMBER"
  , "    `the day it was due` IS A DATE"
  , ""
  , "ASSUME `the daily rate` IS A NUMBER"
  , ""
  , "GIVEN loan IS A Loan"
  , "GIVETH A NUMBER"
  , "`the fine` loan MEANS"
  , "    CONSIDER loan's `the borrower`'s membership"
  , "        WHEN staff THEN 0"
  , "        WHEN student THEN loan's `days late`"
  , "        WHEN visitor THEN loan's `days late` TIMES 5"
  , ""
  , "GIVEN loan IS A Loan"
  , "GIVETH A Charge"
  , "`the charge` loan MEANS"
  , "    Charge WITH"
  , "        amount IS loan's `days late`"
  , "        `the day it was due` IS loan's `the day it was due`"
  , ""
  , "GIVEN member IS A Member"
  , "GIVETH A MAYBE NUMBER"
  , "`the discount` member MEANS"
  , "    IF member's `years of membership` AT LEAST 5 THEN JUST 10 ELSE NOTHING"
  , ""
  , "GIVEN `days late` IS A NUMBER"
  , "      books IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`the fine per book` `days late` books MEANS `days late` DIVIDED BY books"
  , ""
  , "GIVEN `days late` IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`the fine at the daily rate` `days late` MEANS `days late` TIMES `the daily rate`"
  , ""
  , "GIVEN `the book is rare` IS A BOOLEAN"
  , "      `the borrower is staff` IS A BOOLEAN"
  , "      `the rare book fee` IS A NUMBER"
  , "      `the staff fee` IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`the fee` `the book is rare` `the borrower is staff` `the rare book fee` `the staff fee` MEANS"
  , "    IF `the book is rare` AND `the borrower is staff`"
  , "    THEN `the rare book fee`"
  , "    ELSE IF `the borrower is staff`"
  , "          THEN `the staff fee`"
  , "          ELSE 0"
  , ""
  , "GIVEN member IS A Member"
  , "GIVETH A NUMBER"
  , "`the fine per day` member MEANS"
  , "    IF member's membership EQUALS staff THEN 0 ELSE 2"
  , ""
  , "GIVEN loan IS A Loan"
  , "GIVETH A NUMBER"
  , "`the fine for the loan` loan MEANS"
  , "    `the fine per day` (loan's `the borrower`) TIMES loan's `days late`"
  , ""
  , "DECLARE Deposit HAS"
  , "    `the amount` IS A NUMBER"
  , "    `the rate` IS A NUMBER"
  , "    `the interest` IS A NUMBER"
  , "        MEANS `the amount` TIMES `the rate` DIVIDED BY 100"
  , "    `the balance` IS A NUMBER"
  , "        MEANS `the amount` PLUS `the interest`"
  , ""
  , "GIVEN deposit IS A Deposit"
  , "GIVETH A NUMBER"
  , "`the balance of the deposit` deposit MEANS deposit's `the balance`"
  , ""
  , "GIVEN deposit IS A Deposit"
  , "GIVETH A BOOLEAN"
  , "DECIDE `the deposit is large` deposit IF deposit's `the balance` AT LEAST 1000"
  , ""
  , "DECLARE Shelf IS ONE OF red, green, blue"
  , ""
  , "GIVEN shelf IS A Shelf"
  , "      books IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "DECIDE `the red shelf fee` red (JUST n) IS n TIMES 2"
  ]
