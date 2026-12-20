{-# LANGUAGE OverloadedRecordDot #-}
-- | The Wizard ('Ask.askRule'): a rule's inputs, and the fields of the records it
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
import Data.Maybe (fromMaybe)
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
spec = describe "Wizard" $ do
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
      walk rule full = walkWith src rule (obj full)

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

  it "asks a type whose cases have fields as a case and its fields" $ do
    r <- ask deposit "{}" Map.empty
    fmap typeOf r.next `shouldBe` Just (Just (Ask.AskVariant [("waived", []), ("paid", [("amount", Ask.AskNumber)])]))
    (.determined) <$> ask deposit "{\"deposit\": \"waived\"}" Map.empty `shouldReturn` Just True
    (.determined) <$> ask deposit "{\"deposit\": {\"paid\": {\"amount\": 25}}}" Map.empty `shouldReturn` Just True
    (.determined) <$> ask deposit "{\"deposit\": {\"paid\": {\"amount\": 10}}}" Map.empty `shouldReturn` Just False

  it "asks a condition no input gives as it is drawn, yes or no" $ do
    r <- ask readingRoom "{\"member\": {\"holds a guest pass\": true}}" Map.empty
    case r.next of
      Just (Ask.AskBox atomId label) -> do
        label `shouldBe` "`the reading room is open`"
        r' <- ask readingRoom "{\"member\": {\"holds a guest pass\": true}}" (Map.singleton atomId True)
        r'.determined `shouldBe` Just True
      other -> expectationFailure ("expected the box, got " <> show other)
    (.determined) <$> ask readingRoom "{\"member\": {\"holds a guest pass\": false}}" Map.empty `shouldReturn` Just False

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
  -- without that import, and the Wizard used to work the rule out in it: it
  -- asked about a function of the broken module as a yes-or-no question, and
  -- settled the rule from the answer (the QA run of 2026-12-17). Such a file
  -- is not evaluated, so the Wizard asks nothing and says why, with the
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
  where
    allowed = "`the loan is allowed`"
    late = "`the book came back late`"
    deposit = "`the deposit is enough`"
    readingRoom = "`may use the reading room`"
    overnight = "`may borrow overnight`"
    borrower fields = "{\"loan\": {\"the book is rare\": true, \"the borrower\": {" <> fields <> "}}}"
    lookupKey k = \case
      Aeson.Object o -> KeyMap.lookup (Key.fromText k) o
      _ -> Nothing

-- | The atomIds a reply names: of what it settles, and of the boxes and
-- cases it asks about.
idsUsed :: Ask.AskReply -> [T.Text]
idsUsed r = Map.keys r.settled <> concatMap ofQuestion r.open
  where
    ofQuestion = \case
      Ask.AskBox a _ -> [a]
      Ask.AskChoice c -> map (.atomId) c.lanes
      Ask.AskInput {} -> []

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
      V.UBoolVar _ n _ _ a _ -> [(n.label, a)]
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
  Ask.AskBox _ label -> "box: " <> label
  Ask.AskChoice _ -> "choice"

typeOf :: Ask.AskQuestion -> Maybe Ask.AskType
typeOf = \case
  Ask.AskInput _ _ ty -> Just ty
  _ -> Nothing

-- | Ask until the rule is settled, answering each input asked from these
-- values: the inputs asked, in order, and the answer.
walkWith :: Ask.AskSource -> T.Text -> Aeson.Object -> IO ([T.Text], Maybe Bool)
walkWith src rule full = go KeyMap.empty []
  where
    go given asked = do
      r <- either (fail . T.unpack) pure =<< Ask.askRule src rule given Map.empty
      case (r.determined, r.next) of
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
