-- | The Duty tree view as its client meets it: the lens above a contract rule
-- and above a @#TRACE@, and what @l4/dutyTree@ answers for each. What a
-- contract does is the evaluator's, and tested there; these examples say that
-- the tree is the rule as written, and that the stages are the @#TRACE@.
module DutyTreeSpec (spec) where

import Data.Aeson (Value (..), object, toJSON, withObject, (.:), (.:?), (.=))
import Data.Aeson.Types (parseMaybe)
import Data.Foldable (forM_, toList)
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
ask server = askOf server "lease"

askOf :: Server -> String -> Int -> Text -> [(Key.Key, Value)] -> IO (Either Text Value)
askOf server doc n method params = do
  send server (object ["jsonrpc" .= ("2.0" :: Text), "id" .= n, "method" .= method
    , "params" .= object (("textDocument" .= object ["uri" .= docUri server doc]) : params)])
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

-- | A file with these parties and acts, and the answer for its first @#TRACE@.
traced :: [Text] -> IO Value
traced ls = withServer \server -> do
  open server "lease" 1 (Text.unlines (parties <> ls))
  ask server 2 "l4/dutyTree" ["trace" .= (0 :: Int)] >>= either (fail . Text.unpack) pure

parties :: [Text]
parties =
  [ "DECLARE Party IS ONE OF Buyer, Seller"
  , "DECLARE Act IS ONE OF"
  , "  pay HAS"
  , "    amount IS A NUMBER"
  , "  deliver"
  , ""
  ]

stagesOf :: Value -> [Value]
stagesOf = items . at ["run", "stages"]

-- | The cases a way goes by, from the first one on.
lanes :: Value -> [Value]
lanes w = case at ["lane"] w of
  Null -> []
  l -> l : lanes (at ["then"] w)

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

  -- The lens counts every #TRACE of the file, and so does the answer: one with
  -- an error used to be left out of the count, and the next one shown for it.
  it "gives the #TRACE of the lens also after one with an error, and says what that one's is" do
    withServer \server -> do
      let sale = parties <>
            [ "GIVETH DEONTIC Party Act"
            , "`the sale` MEANS PARTY Seller MUST deliver WITHIN 5"
            , ""
            , "#TRACE `the sale` AT 0 WITH"
            , "  PARTY Seller DOES nonsense AT 1"
            , ""
            , "#TRACE `the sale` AT 0 WITH"
            , "  PARTY Seller DOES deliver AT 2" ]
      open server "lease" 1 (Text.unlines sale)
      Right lenses <- ask server 2 "textDocument/codeLens" []
      [ (l, i) | lens <- items lenses, Number i <- [at ["command", "arguments", "1", "trace"] lens], let l = at ["range", "start", "line"] lens ]
        `shouldBe` [(Number 9, 0), (Number 12, 1)]
      Right second <- ask server 3 "l4/dutyTree" ["trace" .= (1 :: Int)]
      at ["run", "line"] second `shouldBe` Number 13
      map (at ["index"]) (items (at ["traces"] second)) `shouldBe` [Number 1]
      ask server 4 "l4/dutyTree" ["trace" .= (0 :: Int)] >>= (`shouldSatisfy` either (Text.isInfixOf "nonsense") (const False))

  it "finds a rule whatever white space its name has" do
    withServer \server -> do
      open server "lease" 1 (Text.unlines (parties <> ["GIVETH DEONTIC Party Act", "`the\x00A0sale  of   it` MEANS PARTY Seller MUST deliver WITHIN 5"]))
      Right lenses <- ask server 2 "textDocument/codeLens" []
      let rules = [ r | lens <- items lenses, at ["command", "command"] lens == String "l4.dutyTree", let r = at ["command", "arguments", "1", "rule"] lens ]
      length rules `shouldBe` 1
      forM_ rules \rule -> do
        Right tree <- ask server 3 "l4/dutyTree" ["rule" .= rule]
        at ["root", "action"] tree `shouldBe` "deliver"

  -- Two cases can start with one duty, so that what is owed does not say which
  -- of them holds.
  it "says which case holds, also through a call, a WHERE and a rule that starts again" do
    loan <- traced
      [ "GIVEN total IS A NUMBER"
      , "GIVETH DEONTIC Party Act"
      , "`the loan` total MEANS"
      , "  IF `the rest` AT MOST 0"
      , "  THEN FULFILLED"
      , "  ELSE IF `the rest` AT MOST 100"
      , "       THEN `one payment` 10"
      , "       ELSE `one payment` 30"
      , "  WHERE"
      , "    `the rest` MEANS total MINUS 1"
      , "    GIVEN days IS A NUMBER"
      , "    GIVETH A DEONTIC Party Act"
      , "    `one payment` days MEANS"
      , "      PARTY Buyer"
      , "      MUST pay part"
      , "      WITHIN days"
      , "      HENCE `the loan` (`the rest` MINUS part)"
      , ""
      , "#TRACE `the loan` 202 AT 0 WITH"
      , "  PARTY Buyer DOES pay 50 AT 1"
      , "  PARTY Buyer DOES pay 60 AT 2"
      , "  PARTY Buyer DOES pay 99 AT 3" ]
    lanes (at ["run", "stages", "0", "way"] loan) `shouldBe` [Number 2]
    map (lanes . at ["moves", "0", "way"]) (drop 1 (stagesOf loan)) `shouldBe` [[Number 2], [Number 1], [Number 0]]
    -- one that starts again at once, until a case has a duty
    skips <- traced
      [ "GIVEN n IS A NUMBER"
      , "GIVETH DEONTIC Party Act"
      , "`the round` n MEANS"
      , "  IF n GREATER THAN 5"
      , "  THEN PARTY Seller MUST deliver WITHIN 5"
      , "  ELSE IF n GREATER THAN 2"
      , "       THEN `the round` (n PLUS 1)"
      , "       ELSE `the round` (n PLUS 2)"
      , ""
      , "#TRACE `the round` 0 AT 0 WITH" ]
    lanes (at ["run", "stages", "0", "way"] skips) `shouldBe` map Number [2, 2, 1, 1, 0]
    -- by what a pattern took apart, in each part of a RAND
    plans <- traced
      [ "DECLARE Plan IS ONE OF"
      , "  once HAS days IS A NUMBER"
      , "  twice HAS first IS A NUMBER, second IS A NUMBER"
      , ""
      , "GIVEN days IS A NUMBER"
      , "GIVETH DEONTIC Party Act"
      , "`deliver within` days MEANS PARTY Seller MUST deliver WITHIN days"
      , ""
      , "GIVEN plan IS A Plan"
      , "GIVETH DEONTIC Party Act"
      , "`the plan` plan MEANS"
      , "  CONSIDER plan"
      , "  WHEN once d THEN `deliver within` d"
      , "  WHEN twice a b THEN"
      , "    IF a GREATER THAN b"
      , "    THEN `deliver within` a"
      , "    ELSE `deliver within` b"
      , ""
      , "#TRACE (`the plan` (twice 3 8)) RAND (`the plan` (once 4)) AT 0 WITH" ]
    map lanes (items (at ["run", "stages", "0", "way"] plans)) `shouldBe` [[Number 1, Number 1], [Number 0]]
    -- one that is settled before there is any duty
    late <- traced
      [ "GIVEN late IS A BOOLEAN, price IS A NUMBER"
      , "GIVETH DEONTIC Party Act"
      , "`the sale` late price MEANS"
      , "  IF late"
      , "  THEN IF price GREATER THAN `the limit`"
      , "       THEN BREACH BY Buyer"
      , "       ELSE BREACH BY Seller"
      , "  ELSE PARTY Buyer MUST pay x WITHIN 5"
      , "`the limit` MEANS 10"
      , ""
      , "#TRACE `the sale` TRUE 3 AT 0 WITH" ]
    at ["run", "stages", "0", "standing"] late `shouldBe` String "breached"
    lanes (at ["run", "stages", "0", "way"] late) `shouldBe` [Number 0, Number 1]

  it "draws the condition of an IF as a decision graph, and says what each of its boxes came to" do
    sale <- traced
      [ "GIVEN urgent IS A BOOLEAN, price IS A NUMBER"
      , "GIVETH DEONTIC Party Act"
      , "`the sale` urgent price MEANS `the delivery` price"
      , "  WHERE"
      , "    `the limit` MEANS 10"
      , "    GIVEN amount IS A NUMBER"
      , "    GIVETH A DEONTIC Party Act"
      , "    `the delivery` amount MEANS"
      , "      IF (NOT urgent) AND amount GREATER THAN 1"
      , "      THEN PARTY Seller MUST deliver WITHIN 9"
      , "      ELSE"
      , "        IF amount GREATER THAN `the limit` OR urgent"
      , "        THEN PARTY Seller MUST deliver WITHIN 2"
      , "        ELSE FULFILLED"
      , ""
      , "#TRACE `the sale` TRUE 7 AT 0 WITH" ]
    let cases = items (at ["root", "body", "lanes"] sale)
        way = at ["run", "stages", "0", "way"] sale
        -- each box of a graph: its id, and what it says
        boxes v = case v of
          Object o | String "UBoolVar" <- at ["$type"] v, Number i <- at ["id", "id"] v -> [(Text.pack (show (round i :: Int)), at ["name", "label"] v)]
                   | otherwise -> foldMap boxes o
          Array a -> foldMap boxes a
          _ -> []
    map (at ["ladder", "body", "$type"]) cases `shouldBe` ["And", "Or", Null]
    lanes way `shouldBe` [Number 1]
    [ [ (label, at [i] told) | (i, label) <- boxes (at ["ladder"] c) ] | (c, told) <- zip cases (items (at ["tests"] way)) ]
      `shouldBe` [ [("urgent", Bool True), ("amount GREATER THAN 1", Bool True)]
                 , [("amount GREATER THAN `the limit`", Bool False), ("urgent", Bool True)] ]
    -- of one box, which case holds says it
    Right lease' <- withServer \server -> do
      open server "lease" 1 lease
      ask server 2 "l4/dutyTree" ["trace" .= (0 :: Int)]
    at ["root", "lanes", "0", "ladder", "body", "$type"] lease' `shouldBe` "UBoolVar"
    at ["run", "stages", "0", "way"] lease' `shouldBe` object ["lane" .= (0 :: Int), "then" .= Null]

  it "follows a duty that a #TRACE has written in it" do
    tree <- traced
      [ "#TRACE (PARTY Buyer MUST pay x WITHIN 5 HENCE (PARTY Seller MUST deliver WITHIN 5)) AT 0 WITH"
      , "  PARTY Buyer DOES pay 1 AT 2" ]
    let first = at ["root", "site"] tree
        second = at ["root", "hence", "site"] tree
    first `shouldNotBe` second
    map (at ["owing", "site"]) (stagesOf tree) `shouldBe` [first, second, Null]
    map (at ["moves", "0", "site"]) (stagesOf tree) `shouldBe` [Null, first, second]
    at ["standing"] (last (stagesOf tree)) `shouldBe` "breached"

  it "writes out a contract that a rule is given, where the rule goes on with it" do
    tree <- traced
      [ "GIVETH DEONTIC Party Act"
      , "`the payment` MEANS PARTY Buyer MUST pay x WITHIN 5"
      , ""
      , "GIVEN next IS A DEONTIC Party Act"
      , "GIVETH DEONTIC Party Act"
      , "`the delivery` next MEANS PARTY Seller MUST deliver WITHIN 5 HENCE next"
      , ""
      , "#TRACE `the delivery` `the payment` AT 0 WITH"
      , "  PARTY Seller DOES deliver AT 1" ]
    map (`at` tree) [["root", "hence", "name"], ["root", "hence", "body", "name"], ["root", "hence", "body", "body", "action"]]
      `shouldBe` ["next", "`the payment`", "pay"]
    at ["root", "hence", "body", "body", "site"] tree `shouldBe` at ["owing", "site"] (stagesOf tree !! 1)

  -- A file numbers its names from 0, so rules of two files can have one number.
  it "tells the rules of two files apart, and says which file each is in" do
    withServer \server -> do
      open server "rent" 1 (Text.unlines (parties <>
        [ "GIVEN n IS A NUMBER"
        , "GIVETH DEONTIC Party Act"
        , "`the rent` n MEANS PARTY Buyer MUST pay x WITHIN 30 HENCE `the rent` (n PLUS 1)" ]))
      forM_ [0 .. 6 :: Int] \pad -> do
        let doc = "main" <> show pad
        open server doc 1 (Text.unlines (["IMPORT rent", ""] <> [ "pad" <> Text.pack (show i) <> " MEANS 0" | i <- [1 .. pad] ] <>
          [ ""
          , "GIVETH DEONTIC Party Act"
          , "`the deposit` MEANS PARTY Buyer MUST pay x WITHIN 10"
          , ""
          , "#TRACE `the deposit` RAND `the rent` 1 AT 0 WITH"
          , ""
          , "#TRACE `the rent` 1 AT 0 WITH"
          , ""
          , "#TRACE `the rent` 2 AT 0 WITH" ]))
        Right both <- askOf server doc (10 + pad * 3) "l4/dutyTree" ["trace" .= (0 :: Int)]
        let (deposit, rent) = (at ["root", "parts", "0"] both, at ["root", "parts", "1"] both)
        at ["rule"] deposit `shouldNotBe` at ["rule"] rent
        at ["body", "hence", "rule"] rent `shouldBe` at ["rule"] rent
        map (at ["body", "file"]) [deposit, rent] `shouldBe` [Null, toJSON (docUri server "rent")]
        -- the view goes on by the rule's name, which this file has none of
        Right found <- askOf server doc (11 + pad * 3) "l4/dutyTree" ["trace" .= (1 :: Int)]
        Right again <- askOf server doc (12 + pad * 3) "l4/dutyTree" ["trace" .= (2 :: Int), "rule" .= at ["rule"] found, "line" .= at ["line"] found]
        map (at ["file"]) [found, again] `shouldBe` replicate 2 (toJSON (docUri server "rent"))
        map (at ["run", "index"]) [found, again] `shouldBe` [Number 1, Number 2]

  it "lets every deadline pass before an event, and stops at some point after the last one" do
    let option =
          [ "GIVETH DEONTIC Party Act"
          , "`the option` MEANS PARTY Buyer MAY pay x WITHIN 1 HENCE FULFILLED LEST `the option`"
          , "" ]
    late <- traced (option <> ["#TRACE `the option` AT 0 WITH", "  PARTY Buyer DOES pay 1 AT 60"])
    map (at ["at"]) (stagesOf late) `shouldBe` map toJSON [0 .. 60 :: Int]
    (at ["standing"] (last (stagesOf late)), at ["run", "more"] late) `shouldBe` ("fulfilled", Bool False)
    endless <- traced (option <> ["#TRACE `the option` AT 0 WITH"])
    length (stagesOf endless) `shouldSatisfy` (< 60)
    at ["run", "more"] endless `shouldBe` Bool True

  it "reads what the clock counts through sums, records and names, and a TIMEZONE by its name" do
    let day e = traced
          [ "`our zone` MEANS \"Asia/Singapore\""
          , "TIMEZONE IS `our zone`"
          , ""
          , "DECLARE Deal HAS"
          , "  price IS A NUMBER"
          , "  `closing day` IS A NUMBER"
          , ""
          , "`signing day` MEANS DATE_SERIAL (DATE_FROM_DMY 2 3 2026)"
          , "`the deal` MEANS Deal WITH price IS 5, `closing day` IS `signing day` PLUS 30"
          , ""
          , "GIVETH DEONTIC Party Act"
          , "`the sale` MEANS PARTY Seller MUST deliver WITHIN 5"
          , ""
          , "#TRACE `the sale` AT " <> e <> " WITH" ]
        kinds = mapM (fmap (at ["clock", "kind"]) . day)
    kinds ["`signing day` PLUS 3", "`the deal`'s `closing day`", "`the deal`'s price", "(`signing day` PLUS 3) MINUS `signing day`"]
      >>= (`shouldBe` ["date", "date", "number", "number"])
    day "0" >>= (`shouldBe` "Asia/Singapore") . at ["clock", "zone"]
