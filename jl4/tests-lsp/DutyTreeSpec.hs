-- | The Duty tree view as its client meets it: the lens above a contract rule
-- and above a @#TRACE@, and what @l4/dutyTree@ answers for each. What a
-- contract does is the evaluator's, and tested there; these examples say that
-- the tree is the rule as written, and that the stages are the @#TRACE@.
module DutyTreeSpec (spec) where

import Data.Aeson (Value (..), object, parseJSON, toJSON, withObject, (.:), (.:?), (.=))
import Data.Aeson.Types (parseEither, parseMaybe)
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
askOf server doc n method params = either (Left . textOf . at ["message"]) Right <$> askWhole server doc n method params
 where
  textOf = \case String t -> t; v -> Text.pack (show v)

-- | A request's result, or its whole error.
askWhole :: Server -> String -> Int -> Text -> [(Key.Key, Value)] -> IO (Either Value Value)
askWhole server doc n method params = do
  send server (object ["jsonrpc" .= ("2.0" :: Text), "id" .= n, "method" .= method
    , "params" .= object (("textDocument" .= object ["uri" .= docUri server doc]) : params)])
  said <- await server (isJust . parseMaybe answered)
  maybe (fail "no answer") pure (listToMaybe (mapMaybe (parseMaybe answered) said))
 where
  answered = withObject "message" \o -> do
    i <- o .: "id"
    if i /= n then fail "another's" else o .:? "error" >>= \case
      Just e -> pure (Left e)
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

-- | What a request is refused with, for a contract in @parties@' words.
refusal :: Server -> String -> [(Key.Key, Value)] -> [Text] -> IO Text
refusal server doc params ls = do
  open server doc 1 (Text.unlines (parties <> ls))
  either id (const "a tree") <$> askOf server doc 2 "l4/dutyTree" params

-- | The rule @the sale@ with this body, whose lines are 9 and on after those of
-- @parties@.
theSale :: [Text] -> [Text]
theSale body = ["GIVETH DEONTIC Party Act", "`the sale` MEANS"] <> map ("  " <>) body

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
      map (\ k -> at ["failures", "0", k] (last stages)) ["by", "because"] `shouldBe` ["Tenant", "the rent was not paid"]

  it "says so when the file no longer has the rule" do
    withServer \server -> do
      open server "lease" 1 lease
      ask server 2 "l4/dutyTree" ["rule" .= ("`the loan`" :: Text)] >>= (`shouldSatisfy` either (Text.isInfixOf "no longer has this rule") (const False))

  -- While somebody types, the file often cannot be read: a view then leaves the
  -- tree it has. A contract that is refused now must not stay drawn as it was.
  it "says in the error's data that the file could not be read for now, and never with a refusal" do
    withServer \server -> do
      let sale = ["rule" .= ("`the sale`" :: Text)]
          contract ls = Text.unlines (parties <> theSale ls)
          failed doc text = do
            open server doc 1 text
            askWhole server doc 2 "l4/dutyTree" sale >>= \case
              Left e -> pure (at ["message"] e, at ["data"] e)
              Right _ -> fail (doc <> ": a tree")
          forNow = object ["unread" .= True]
          says part (message, more) = more == forNow && either (const False) (Text.isInfixOf part) (parseEither parseJSON message)
      failed "unreadable" (contract ["PARTY Buyer MUST pay amount WITHIN ("]) >>= (`shouldSatisfy` says "cannot be read as L4")
      failed "gone" (Text.unlines parties) >>= (`shouldSatisfy` says "no longer has this rule")
      failed "wrong" (contract ["PARTY Buyer MUST pay nonsense WITHIN \"five\""]) >>= (`shouldBe` forNow) . snd
      failed "refused" (contract ["EXPIRES AFTER 30", "  PARTY Buyer MUST pay amount WITHIN 5"])
        >>= (`shouldBe` (String "The duty tree does not show this contract yet: it uses EXPIRES (line 9).", Null))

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

  -- A tree with a part missing would say something else than the contract.
  describe "a contract with a form that the tree does not show" do
    let why form = "The duty tree does not show this contract yet: it uses " <> form <> "."
        refused :: String -> Text -> [Text] -> Spec
        refused name form ls = it (name <> " is not drawn, and the answer says so") do
          withServer \server -> refusal server "lease" ["rule" .= ("`the sale`" :: Text)] ls >>= (`shouldBe` why form)
        duty ls = theSale (["PARTY Buyer", "MUST pay amount"] <> ls)
    refused "EVERY with ONCE ALL HAVE" "EVERY (line 9) and ONCE ALL HAVE (line 12)"
      (theSale ["EVERY p IN (LIST Buyer, Seller)", "  MUST deliver", "  WITHIN 5", "  ONCE ALL HAVE", "  HENCE FULFILLED"])
    refused "EVERY with UPON EACH" "EVERY (line 9) and UPON EACH (line 12)"
      (theSale ["EVERY p IN (LIST Buyer, Seller)", "  MUST deliver", "  WITHIN 5", "  UPON EACH", "  HENCE FULFILLED"])
    refused "UNTIL over a part" "UNTIL (line 9)" (theSale ["UNTIL PARTY Buyer DOES deliver", "  PARTY Buyer MUST pay amount WITHIN 5"])
    refused "EXPIRES" "EXPIRES (line 9)" (theSale ["EXPIRES AFTER 30", "  PARTY Buyer MUST pay amount WITHIN 5"])
    refused "the UNTIL of a ban" "UNTIL (line 9)" (theSale ["PARTY Buyer MUST NOT deliver UNTIL PARTY Seller DOES deliver"])
    refused "AFTER" "AFTER (line 11)" (duty ["AFTER 3", "WITHIN 5"])
    refused "a WITHIN that counts from another moment" "WITHIN with OF (line 11)" (duty ["WITHIN 5 OF THE ARMING"])
    refused "BEFORE a date" "BEFORE (line 11)" (duty ["BEFORE (DATE_FROM_DMY 2 3 2026)"])
    refused "RECORD" "RECORD (line 12)" (duty ["WITHIN 5", "HENCE RECORD `paid` IS TRUE", "      HENCE FULFILLED"])
    refused "COMMIT" "COMMIT (line 12)" (duty ["WITHIN 5", "HENCE COMMIT `paid` IS TRUE", "      HENCE FULFILLED"])
    refused "ATTEST" "ATTEST (line 12)" (duty ["WITHIN 5", "HENCE ATTEST `paid` IS TRUE", "      HENCE FULFILLED"])
    refused "RECALL in a PROVIDED" "RECALL (line 11)" (duty ["PROVIDED RECALL `paid` EQUALS JUST TRUE", "WITHIN 5"])
    refused "a read of what became of a duty" "EVER FAILED (line 13)"
      (duty ["WITHIN 5", "LEST PARTY Seller MAY deliver", "     PROVIDED EVER FAILED (PARTY Buyer MUST pay _)", "     WITHIN 5"])
    refused "the moment a duty began, in a PROVIDED" "THE DEADLINE (line 13)"
      (duty ["WITHIN 5", "HENCE PARTY Buyer MUST pay more", "      PROVIDED more AT LEAST THE DEADLINE", "      WITHIN 5"])
    refused "a read in the condition of an IF" "RECALL (line 9)"
      (theSale ["IF RECALL `paid` EQUALS JUST TRUE", "THEN FULFILLED", "ELSE PARTY Buyer MUST pay amount WITHIN 5"])
    refused "a read in the words for a party" "RECALL (line 9)" (theSale ["PARTY (IF RECALL `paid` EQUALS JUST TRUE THEN Buyer ELSE Seller) MUST deliver WITHIN 5"])
    refused "a read in a WITHIN" "RECALL (line 11)" (duty ["WITHIN (IF RECALL `paid` EQUALS JUST TRUE THEN 5 ELSE 10)"])
    refused "a read in a helper" "RECALL (line 7)"
      (["`already paid` MEANS RECALL `paid` EQUALS JUST TRUE", ""] <> theSale ["IF `already paid` THEN FULFILLED ELSE PARTY Buyer MUST pay amount WITHIN 5"])
    refused "a form in a rule that it calls" "AFTER (line 8)"
      (["GIVETH DEONTIC Party Act", "`the delivery` MEANS PARTY Seller MUST deliver AFTER 1 WITHIN 5", ""] <> theSale ["PARTY Buyer MUST pay amount WITHIN 5 HENCE `the delivery`"])
    refused "more than three forms" "AFTER (line 11), WITHIN with OF (line 12), THE ARMING (line 12) and 2 more"
      (duty ["AFTER 3", "WITHIN 5 OF (THE ARMING PLUS 1)", "HENCE RECORD `paid` IS TRUE", "      HENCE UNTIL PARTY Buyer DOES deliver", "              PARTY Seller MUST deliver WITHIN 5"])

    it "is refused also for a #TRACE of it, for what only the #TRACE runs, and for a read in an imported file" do
      withServer \server -> do
        let trace' = ["trace" .= (0 :: Int)]
        refusal server "one" trace' (duty ["AFTER 3", "WITHIN 5"] <> ["", "#TRACE `the sale` AT 0 WITH"]) >>= (`shouldBe` why "AFTER (line 11)")
        refusal server "two" trace' (theSale ["PARTY Seller MUST deliver WITHIN 5"] <> ["", "#TRACE `the sale` RAND (PARTY Buyer MUST pay n AFTER 1 WITHIN 5) AT 0 WITH"])
          >>= (`shouldBe` why "AFTER (line 11)")
        open server "notes" 1 "`already paid` MEANS RECALL `paid` EQUALS JUST TRUE\n`was it paid` MEANS `already paid`"
        open server "reads" 1 (Text.unlines (["IMPORT notes"] <> parties <> duty ["PROVIDED amount AT LEAST 5 OR `was it paid`", "WITHIN 5"]))
        askOf server "reads" 9 "l4/dutyTree" ["rule" .= ("`the sale`" :: Text)] >>= (`shouldBe` Left (why "RECALL (line 1 of notes.l4)")) . fmap (const ())

    it "has its lens, which is the click that shows the sentence" do
      withServer \server -> do
        open server "lease" 1 (Text.unlines (parties <> duty ["AFTER 3", "WITHIN 5"]))
        Right lenses <- ask server 2 "textDocument/codeLens" []
        length [ () | lens <- items lenses, at ["command", "command"] lens == String "l4.dutyTree" ] `shouldBe` 1

  it "draws a rule whose WITHIN is a calendar period, and does not run a #TRACE of it" do
    withServer \server -> do
      open server "months" 1 (Text.unlines (["IMPORT periods"] <> parties <> theSale ["PARTY Buyer MUST pay amount WITHIN 2 months"] <> ["", "#TRACE `the sale` AT (DATE_FROM_DMY 1 2 2026) WITH"]))
      Right tree <- askOf server "months" 2 "l4/dutyTree" ["rule" .= ("`the sale`" :: Text)]
      at ["root", "action"] tree `shouldBe` "pay"
      askOf server "months" 3 "l4/dutyTree" ["trace" .= (0 :: Int)]
        >>= (`shouldBe` Left "The duty tree does not show this #TRACE yet: it uses WITHIN 2 months (line 10).") . fmap (const ())

  it "runs a #TRACE with what a WITH gives a section GIVEN, also where a HENCE gives it another" do
    tree <- traced
      [ "\xA7 Terms"
      , "  GIVEN period IS A NUMBER"
      , ""
      , "GIVETH DEONTIC Party Act"
      , "`the sale` MEANS PARTY Buyer MUST pay amount PROVIDED amount AT LEAST period WITHIN period"
      , ""
      , "GIVETH DEONTIC Party Act"
      , "`the long sale` MEANS PARTY Seller MUST deliver WITHIN period HENCE (`the sale` WITH period IS 9)"
      , ""
      , "#TRACE `the long sale` WITH period IS 5 AT 0 WITH"
      , "  PARTY Seller DOES deliver AT 1"
      , "  PARTY Buyer DOES pay 6 AT 2"
      , "  PARTY Buyer DOES pay 9 AT 3" ]
    map (at ["owing", "due"]) (stagesOf tree) `shouldBe` [Number 5, Number 10, Number 10, Null]
    map (at ["moves", "0", "did"]) (stagesOf tree) `shouldBe` [Null, "taken", "refused", "taken"]

  describe "a WITH that gives a section's input beside the rule's own" do
    let sections = ["\xA7 Terms", "  GIVEN period IS A NUMBER", "        instead IS A DEONTIC Party Act", ""]
        -- its own inputs are not in the order that a call below has them in
        delivery =
          [ "GIVEN next IS A DEONTIC Party Act"
          , "      days IS A NUMBER"
          , "GIVETH DEONTIC Party Act"
          , "`the delivery` next days MEANS PARTY Seller MUST deliver WITHIN days HENCE next LEST instead"
          , "" ]
        duty tree path = (at (path <> ["party"]) tree, at (path <> ["action"]) tree, at (path <> ["site"]) tree)
        owed s = (at ["owing", "party"] s, at ["owing", "action"] s, at ["owing", "site"] s)

    it "draws what each name was given, in whatever order the WITH has them" do
      tree <- traced (sections <> delivery <>
        [ "GIVETH DEONTIC Party Act"
        , "`the sale` MEANS"
        , "  `the delivery` WITH"
        , "    instead IS (PARTY Seller MUST pay back WITHIN 3)"
        , "    days IS 4"
        , "    next IS (PARTY Buyer MUST pay price WITHIN 2)"
        , ""
        , "#TRACE `the sale` AT 0 WITH"
        , "  PARTY Seller DOES deliver AT 1" ])
      at ["root", "args"] tree `shouldBe`
        toJSON ["PARTY Buyer MUST pay price WITHIN 2", "4", "WITH instead IS PARTY Seller MUST pay back WITHIN 3" :: Text]
      let hence = duty tree ["root", "body", "hence", "body"]
          lest = duty tree ["root", "body", "lest", "body"]
      map (at ["inputs"]) [ at ["root", "body", side, "body"] tree | side <- ["hence", "lest"] ]
        `shouldBe` [toJSON ["price" :: Text], toJSON ["back" :: Text]]
      owed (stagesOf tree !! 1) `shouldBe` hence
      hence `shouldNotBe` lest

    it "reads the section's input in the rules that a rule calls, and in no argument beside it" do
      tree <- traced (sections <> delivery <>
        [ "GIVETH DEONTIC Party Act"
        , "`the payment` MEANS PARTY Buyer MUST pay price WITHIN period LEST instead"
        , ""
        , "GIVEN after IS A DEONTIC Party Act"
        , "GIVETH DEONTIC Party Act"
        , "`the terms` after MEANS `the delivery` after period"
        , ""
        , "GIVETH DEONTIC Party Act"
        , "`the sale` MEANS"
        , "  `the terms` WITH period IS 4, after IS `the payment`, instead IS (PARTY Seller MUST deliver WITHIN 3)"
        , ""
        , "#TRACE `the sale` WITH period IS 6, instead IS (PARTY Buyer MUST pay back WITHIN 8) AT 0 WITH"
        , "  PARTY Seller DOES deliver AT 1"
        , "  PARTY Seller DOES deliver AT 9" ])
      let called = at ["root", "body", "body"] tree
          payment = at ["hence", "body", "body", "body"] called
      map (at ["owing", "due"]) (stagesOf tree) `shouldBe` [Number 4, Number 7, Number 15, Number 15, Null]
      map (owed . (stagesOf tree !!)) [0, 1, 2]
        `shouldBe` [duty called [], duty payment [], duty payment ["lest", "body"]]
      at ["lest", "body", "action"] called `shouldBe` "deliver"
      at ["lest", "body", "site"] called `shouldNotBe` at ["site"] called

    it "says by its name what an act was done with, and what the clock counts" do
      tree <- traced (take 2 sections <>
        [ ""
        , "GIVEN d IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`the day` d MEANS d PLUS period"
        , ""
        , "GIVEN full IS A NUMBER"
        , "GIVETH AN Act"
        , "`pay less` full MEANS pay (full MINUS period)"
        , ""
        , "#TRACE (PARTY Buyer MUST pay x WITHIN 5) AT (`the day` WITH period IS 3, d IS (DATE_SERIAL (DATE_FROM_DMY 1 2 2026))) WITH"
        , "  PARTY Buyer DOES (`pay less` WITH period IS 2, full IS 9) AT (`the day` WITH period IS 4, d IS (DATE_SERIAL (DATE_FROM_DMY 1 2 2026)))" ])
      at ["clock", "kind"] tree `shouldBe` "date"
      [ (at ["name"] i, at ["value"] i) | i <- items (at ["event", "inputs"] (last (stagesOf tree))) ]
        `shouldBe` [("full", "9"), ("period", "2")]

  it "counts a #TRACE that starts at a date in days" do
    tree <- traced (theSale ["PARTY Buyer MUST pay amount WITHIN 5", "LEST PARTY Seller MAY deliver WITHIN 3"] <> ["", "#TRACE `the sale` AT (DATE_FROM_DMY 1 2 2026) WITH"])
    at ["clock", "kind"] tree `shouldBe` "date"
    map (at ["at"]) (stagesOf tree) `shouldBe` map Number [740012, 740017, 740020]
    map (at ["cause"]) (stagesOf tree) `shouldBe` ["start", "passed", "passed"]

  it "says when a WITHIN passes that is worked out from what the rule was given, or from the act before" do
    tree <- traced
      [ "GIVEN days IS A NUMBER"
      , "GIVETH DEONTIC Party Act"
      , "`the sale` days MEANS"
      , "  PARTY Buyer MUST pay amount WITHIN `twice the days`"
      , "  HENCE PARTY Seller MUST deliver WITHIN amount"
      , "  WHERE `twice the days` MEANS days TIMES 2"
      , ""
      , "#TRACE `the sale` 4 AT 0 WITH"
      , "  PARTY Buyer DOES pay 7 AT 1" ]
    map (at ["owing", "due"]) (stagesOf tree) `shouldBe` [Number 8, Number 8, Null]
    map (at ["at"]) (stagesOf tree) `shouldBe` map Number [0, 1, 8]
    map (at ["standing"]) (stagesOf tree) `shouldBe` ["open", "open", "breached"]

  it "takes the events in the order of their times, as the run does" do
    let payThenDeliver events = traced (theSale ["PARTY Buyer MUST pay amount WITHIN 5", "HENCE PARTY Seller MUST deliver WITHIN 5"] <> ["", "#TRACE `the sale` AT 0 WITH"] <> events)
        (paid, delivered) = ("  PARTY Buyer DOES pay 1 AT 2", "  PARTY Seller DOES deliver AT 4")
    [inOrder, written'] <- mapM payThenDeliver [[paid, delivered], [delivered, paid]]
    map (at ["standing"]) (stagesOf inOrder) `shouldBe` ["open", "open", "fulfilled"]
    stagesOf written' `shouldBe` stagesOf inOrder

  it "names every party that a breach names" do
    tree <- traced ["#TRACE ((PARTY Buyer MUST pay x WITHIN 5) ROR (PARTY Seller MUST deliver WITHIN 5)) AT 0 WITH"]
    at ["standing"] (last (stagesOf tree)) `shouldBe` "breached"
    map (at ["by"]) (items (at ["failures"] (last (stagesOf tree)))) `shouldBe` ["Buyer", "Seller"]

  it "gives each failure that a breach names its own reason" do
    let late = "(PARTY Buyer MUST pay x WITHIN 3 LEST BREACH BECAUSE \"the money was late\")"
        failures contract = do
          tree <- traced ["#TRACE (" <> contract <> ") AT 0 WITH"]
          pure [ (at ["by"] f, at ["because"] f) | f <- items (at ["failures"] (last (stagesOf tree))) ]
    failures (late <> " RAND (PARTY Seller MUST deliver WITHIN 3)")
      >>= (`shouldBe` [(Null, "the money was late"), ("Seller", Null)])
    failures (late <> " ROR (PARTY Seller MUST deliver WITHIN 3 LEST BREACH BY Seller BECAUSE \"no  goods\")")
      >>= (`shouldBe` [(Null, "the money was late"), ("Seller", "no  goods")])

  it "says that a breach is provisional where the run does" do
    let provisional events = do
          tree <- traced
            (["#TRACE ((PARTY Buyer MUST NOT pay x WITHIN 9) RAND (PARTY Seller MUST NOT deliver WITHIN 9)) AT 0 WITH", "  PARTY Buyer DOES pay 1 AT 2"] <> events)
          pure [ (at ["standing"] s, at ["provisional"] s) | s <- drop 1 (stagesOf tree) ]
    provisional [] >>= (`shouldBe` [("breached", Bool True)])
    -- a later event shows that nothing more came at that moment
    provisional ["  PARTY Seller DOES deliver AT 3"] >>= (`shouldBe` [("breached", Bool True), ("breached", Null)])

  it "gives a contract that comes out of a function, a field or a JUST as its text" do
    tree <- traced
      [ "DECLARE Terms HAS next IS A DEONTIC Party Act"
      , ""
      , "GIVEN f IS A FUNCTION FROM NUMBER TO DEONTIC Party Act"
      , "      terms IS A Terms"
      , "      m IS A MAYBE (DEONTIC Party Act)"
      , "GIVETH DEONTIC Party Act"
      , "`worked out` f terms m MEANS"
      , "  CONSIDER m"
      , "  WHEN JUST c THEN f 3 RAND terms's next RAND c"
      , "  OTHERWISE FULFILLED"
      , ""
      , "GIVEN n IS A NUMBER"
      , "GIVETH DEONTIC Party Act"
      , "`the payment` n MEANS PARTY Buyer MUST pay x WITHIN n"
      , ""
      , "#TRACE `worked out` `the payment` (Terms (`the payment` 4)) (JUST (`the payment` 5)) AT 0 WITH" ]
    [ (at ["kind"] n, at ["text"] n) | n <- items (at ["root", "lanes", "0", "body", "parts"] tree) ]
      `shouldBe` [("other", "f OF 3"), ("other", "terms's next"), ("other", "c")]
    -- what is owed under them is said all the same
    map (at ["due"]) (items (at ["owing", "all"] (stagesOf tree !! 0))) `shouldBe` map Number [3, 4, 5]

  it "keeps the spaces of a text, which make it another text" do
    tree <- withServer \server -> do
      open server "lease" 1 (Text.unlines
        [ "DECLARE Actor IS ONE OF alice"
        , "DECLARE Act IS ONE OF call HAS why IS A STRING"
        , "#TRACE (PARTY alice   MUST call \"a  b\"   WITHIN 9) AT 0 WITH"
        , "  PARTY alice DOES call \"a b\" AT 1"
        , "  PARTY alice DOES call \"a  b\" AT 2" ])
      ask server 2 "l4/dutyTree" ["trace" .= (0 :: Int)] >>= either (fail . Text.unpack) pure
    at ["title"] tree `shouldBe` "PARTY alice MUST call \"a  b\" WITHIN 9"
    at ["root", "inputs"] tree `shouldBe` toJSON ["\"a  b\"" :: Text]
    [ (at ["event", "inputs", "0", "value"] s, at ["moves", "0", "did"] s) | s <- drop 1 (stagesOf tree) ]
      `shouldBe` [("\"a b\"", "passed"), ("\"a  b\"", "taken")]

  -- the evaluator goes on with the other side of a RAND; what it does there is
  -- told, and nothing is said to be owed under a breach
  it "says what comes of the other duties once one is breached, each at its place" do
    tree <- traced (theSale ["(PARTY Buyer MUST pay x WITHIN 5)", "RAND (PARTY Seller MUST deliver WITHIN 20)"] <> ["", "#TRACE `the sale` AT 0 WITH", "  PARTY Seller DOES deliver AT 10"])
    let places = map (\ side -> at ["root", "parts", side, "site"] tree) ["0", "1"]
        told s = [ (at ["site"] m, at ["did"] m, at ["at"] m) | m <- items (at ["moves"] s) ]
    map (at ["standing"]) (stagesOf tree) `shouldBe` ["open", "breached", "breached"]
    map (at ["owing"]) (drop 1 (stagesOf tree)) `shouldBe` [Null, Null]
    [ m | m@(_, did, _) <- told (last (stagesOf tree)), did == "taken" ] `shouldBe` [(places !! 1, "taken", Number 10)]
    [ place | s <- stagesOf tree, (place, _, _) <- told s, place `notElem` places ] `shouldBe` []

  it "tells a payment once where one rule is used for two people" do
    let payments contract = do
          tree <- withServer \server -> do
            open server "lease" 1 (Text.unlines
              [ "DECLARE Actor IS ONE OF alice, bob"
              , "DECLARE Act IS ONE OF pay"
              , "ASSUME excused IS A BOOLEAN"
              , ""
              , "GIVEN who IS AN Actor"
              , "GIVETH A DEONTIC Actor Act"
              , "`pays` who MEANS PARTY who MUST pay WITHIN 10 HENCE `pays` who"
              , ""
              , "GIVEN who IS AN Actor"
              , "GIVETH A DEONTIC Actor Act"
              , "`may be excused` who MEANS"
              , "  PARTY who MUST pay WITHIN 10 HENCE `may be excused` who LEST (IF excused THEN FULFILLED ELSE BREACH)"
              , ""
              , "#TRACE (" <> contract <> ") AT 0 WITH"
              , "  PARTY bob DOES pay AT 1"
              , "  PARTY alice DOES pay AT 2" ])
            ask server 2 "l4/dutyTree" ["trace" .= (0 :: Int)] >>= either (fail . Text.unpack) pure
          pure [ length [ () | m <- items (at ["moves"] s), at ["did"] m == "taken" ] | s <- take 3 (stagesOf tree) ]
    payments "`pays` alice RAND `pays` bob" >>= (`shouldBe` [0, 1, 1])
    payments "`pays` alice ROR `pays` bob" >>= (`shouldBe` [0, 1, 1])
    -- a side that may read an input nothing gives is run after the other side,
    -- and not in step with it
    payments "`may be excused` alice ROR `may be excused` bob" >>= (`shouldBe` [0, 1, 1])
