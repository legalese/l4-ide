-- | The Duty tree view as its client meets it: the lens above a contract rule
-- and above a @#TRACE@, and what @l4/dutyTree@ answers for each. What a
-- contract does is the evaluator's, and tested there; these examples say that
-- the tree is the rule as written, and that the stages are the @#TRACE@.
module DutyTreeSpec (spec) where

import Data.Aeson (Value (..), object, withObject, (.:), (.:?), (.=))
import Data.Aeson.Types (parseMaybe)
import Data.Foldable (toList)
import Data.Maybe (isJust, listToMaybe, mapMaybe)
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.Aeson.Key as Key

import FileCheckedSpec (Server, await, docUri, open, send, withServer)

import Test.Hspec

-- | A rule with each part a duty can have, one that starts again, and two
-- traces: one that goes through its HENCE after an act its PROVIDED refuses,
-- and one that only lets the deadlines pass.
lease :: Text
lease = Text.unlines
  [ "DECLARE Party IS ONE OF Tenant, Landlord"
  , "DECLARE Act IS ONE OF"
  , "  `pay the rent` HAS"
  , "    amount IS A NUMBER"
  , "    `in time` IS A BOOLEAN"
  , "  `send a reminder`"
  , ""
  , "GIVEN month IS A NUMBER"
  , "GIVETH DEONTIC Party Act"
  , "`the lease` month MEANS"
  , "  IF month AT MOST 2"
  , "  THEN PARTY Tenant"
  , "       MUST `pay the rent` amount ok PROVIDED amount AT LEAST 100 AND ok"
  , "       WITHIN 10"
  , "       HENCE `the lease` (month PLUS 1)"
  , "       LEST PARTY Landlord"
  , "            MAY `send a reminder`"
  , "            WITHIN 5"
  , "            HENCE FULFILLED"
  , "            LEST BREACH BY Tenant BECAUSE \"the rent was not paid\""
  , "  ELSE FULFILLED"
  , ""
  , "#TRACE `the lease` 2 AT 0 WITH"
  , "  PARTY Tenant DOES `pay the rent` 100 FALSE AT 3"
  , "  PARTY Tenant DOES `pay the rent` 100 TRUE AT 4"
  , ""
  , "#TRACE `the lease` 1 AT 0 WITH"
  ]

-- | A request's result, or its error's message.
ask :: Server -> Int -> Text -> [(Key.Key, Value)] -> IO (Either Text Value)
ask server n method params = do
  send server (object ["jsonrpc" .= ("2.0" :: Text), "id" .= n, "method" .= method
    , "params" .= object (("textDocument" .= object ["uri" .= docUri server "lease"]) : params)])
  said <- await server (isJust . parseMaybe answered)
  maybe (fail "no answer") pure (listToMaybe (mapMaybe (parseMaybe answered) said))
 where
  answered = withObject "message" \o -> do
    i <- o .: "id"
    if i /= n then fail "another's" else o .:? "error" >>= \case
      Just e -> Left <$> e .: "message"
      Nothing -> Right <$> o .: "result"

-- | What is under a path of keys and places; 'Null' where there is nothing.
at :: [Text] -> Value -> Value
at path v = case (path, v) of
  ([], _) -> v
  (k : ks, Object o) -> maybe Null (at ks) (KeyMap.lookup (Key.fromText k) o)
  (k : ks, Array xs) | [(i, "")] <- reads (Text.unpack k), x : _ <- drop i (toList xs) -> at ks x
  _ -> Null

items :: Value -> [Value]
items = \case Array xs -> toList xs; _ -> []

spec :: Spec
spec = describe "l4/dutyTree" do
  it "is offered above a contract rule and above each of its #TRACEs, with what to ask for" do
    withServer \server -> do
      open server "lease" 1 lease
      Right lenses <- ask server 2 "textDocument/codeLens" []
      let duty l = if at ["command", "command"] l == String "l4.dutyTree" then Just (at ["command", "arguments", "1"] l) else Nothing
      mapMaybe duty (items lenses) `shouldMatchList`
        [ object ["rule" .= ("`the lease`" :: Text), "line" .= (8 :: Int)], object ["trace" .= (0 :: Int)], object ["trace" .= (1 :: Int)] ]

  it "gives the rule as it is written, a call of itself as where it starts again" do
    withServer \server -> do
      open server "lease" 1 lease
      Right tree <- ask server 2 "l4/dutyTree" ["rule" .= ("`the lease`" :: Text)]
      let duty = at ["root", "lanes", "0", "body"] tree
      at ["root", "kind"] tree `shouldBe` String "cases"
      map (at ["keyword"]) (items (at ["root", "lanes"] tree)) `shouldBe` ["IF", "ELSE"]
      map (`at` duty) [["party"], ["modal"], ["action"], ["within"], ["provided"], ["ladder", "body", "$type"], ["hence", "kind"], ["lest", "modal"], ["lest", "lest", "because"]]
        `shouldBe` ["Tenant", "MUST", "`pay the rent`", "10", "amount AT LEAST 100 AND ok", "And", "again", "MAY", "the rent was not paid"]
      at ["inputs"] duty `shouldBe` Array (pure "amount" <> pure "ok")

  it "gives a rule by itself without a run, whatever #TRACEs the file has of it" do
    withServer \server -> do
      open server "lease" 1 lease
      Right tree <- ask server 2 "l4/dutyTree" ["rule" .= ("`the lease`" :: Text)]
      map (at ["index"]) (items (at ["traces"] tree)) `shouldBe` [Number 0, Number 1]
      at ["run"] tree `shouldBe` Null
      -- nor another of the rule's, when the one asked for is gone
      Right gone <- ask server 3 "l4/dutyTree" ["rule" .= ("`the lease`" :: Text), "trace" .= (7 :: Int)]
      at ["run"] gone `shouldBe` Null

  it "says after each event what is owed, and what a PROVIDED made of it" do
    withServer \server -> do
      open server "lease" 1 lease
      Right tree <- ask server 2 "l4/dutyTree" ["trace" .= (0 :: Int)]
      let stages = items (at ["run", "stages"] tree)
      at ["rule"] tree `shouldBe` String "`the lease`"
      map (at ["cause"]) stages `shouldBe` ["start", "event", "event"]
      at ["event"] (stages !! 1) `shouldBe` object
        [ "party" .= ("Tenant" :: Text), "action" .= ("`pay the rent`" :: Text)
        , "inputs" .= [object ["name" .= n, "value" .= v] | (n, v) <- [("amount", "100"), ("`in time`", "FALSE")] :: [(Text, Text)]] ]
      map (at ["standing"]) stages `shouldBe` ["open", "open", "fulfilled"]
      map (at ["owing", "due"]) stages `shouldBe` [Number 10, Number 10, Null]
      map (at ["moves", "0", "did"]) stages `shouldBe` [Null, "refused", "taken"]
      map (at ["moves", "0", "to"]) stages `shouldBe` [Null, Null, "hence"]
      [ [ v | (_, v) <- KeyMap.toAscList o ] | Object o <- map (at ["moves", "0", "tests"]) stages ]
        `shouldBe` [[Bool True, Bool False], [Bool True, Bool True]]

  it "lets the deadlines after the last event pass, each with what follows it" do
    withServer \server -> do
      open server "lease" 1 lease
      Right tree <- ask server 2 "l4/dutyTree" ["rule" .= ("`the lease`" :: Text), "trace" .= (1 :: Int)]
      let stages = items (at ["run", "stages"] tree)
      map (at ["cause"]) stages `shouldBe` ["start", "passed", "passed"]
      map (at ["at"]) stages `shouldBe` [Number 0, Number 10, Number 15]
      map (at ["owing", "party"]) stages `shouldBe` ["Tenant", "Landlord", Null]
      map (at ["standing"]) stages `shouldBe` ["open", "open", "breached"]
      map (`at` last stages) [["by"], ["because"]] `shouldBe` ["Tenant", "the rent was not paid"]

  it "says so when the file no longer has the rule" do
    withServer \server -> do
      open server "lease" 1 lease
      ask server 2 "l4/dutyTree" ["rule" .= ("`the loan`" :: Text)] >>= (`shouldSatisfy` either (Text.isInfixOf "no longer has this rule") (const False))
