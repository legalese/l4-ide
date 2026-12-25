{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
-- | What a record holds (legalese/l4-ide#1093): its value as it was when the record was
-- made, with everything in it. A clerk records on day 2 what the official record says of
-- a parcel, and the courier ships it on day 3.
module RecordedWholeSpec (spec) where

import System.Timeout (timeout)
import Test.Hspec

import Base (for, for_)
import qualified Data.Text as Text
import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)

import L4.API.VirtualFS (checkWithImports, vfsFromList)
import L4.EvaluateLazy
import L4.EvaluateLazy.Machine (emptyEnvironment)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.Print (prettyLayout)
import L4.TracePolicy (apiDefaultPolicy)

-- | A directive's answer and ledger as @l4 run@ prints them, on one line and without
-- the time of day a record was made.
run :: (EvalConfig -> EvalConfig) -> Text.Text -> IO Text.Text
run set src = case checkWithImports (vfsFromList []) src of
  Left errs -> fail ("typecheck failed: " <> show errs)
  Right r -> do
    cfg <- set <$> resolveEvalConfig (Just (UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0))) apiDefaultPolicy
    (_, results) <- execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
    case results of
      [res] -> pure (Text.unwords (Text.words (prettyEvalDirectiveResult res)))
      _     -> fail ("expected one directive, got " <> show (length results))

-- | The clerk records a value of the contract's own making.
records :: Text.Text -> Text.Text
records value = clerk value "FULFILLED"

-- | The clerk also records on day 5 something of what was recorded on day 2.
readsBack :: Text.Text -> Text.Text -> Text.Text
readsBack value what = clerk value ("(PARTY Clerk MUST sign WITHIN 30 HENCE COMMIT `read back` IS (" <> what <> ") HENCE FULFILLED)")

clerk :: Text.Text -> Text.Text -> Text.Text
clerk value next = module_
  ("GIVETH A DEONTIC Party Action\nc MEANS (PARTY Courier MUST ship WITHIN 14 HENCE COMMIT `shipped` IS 3 HENCE FULFILLED)\n  RAND (PARTY Clerk MUST check WITHIN 30 HENCE COMMIT `noted` IS (" <> value <> ") HENCE " <> next <> ")")
  "#EVAL EVALTRACE c 0 (LIST (EVENT Clerk check 2), (EVENT Courier ship 3), (EVENT Clerk sign 5))"

-- | A contract and a directive after what they share.
module_ :: Text.Text -> Text.Text -> Text.Text
module_ contract directive = Text.unlines
  [ "IMPORT prelude"
  , "DECLARE Party IS ONE OF Buyer, Courier, Clerk"
  , "DECLARE Action IS ONE OF ship, check, sign"
  , "DECLARE Entry HAS what IS A STRING"
  , "                  held IS A MAYBE NUMBER"
  , "DECLARE Rule HAS name IS A STRING"
  , "                 apply IS A FUNCTION FROM NUMBER TO MAYBE NUMBER"
  , "GIVETH A MAYBE NUMBER"
  , "seen MEANS RECALL OFFICIAL's `shipped`"
  , "GIVEN n IS A NUMBER"
  , "GIVETH A LIST OF NUMBER"
  , "`counting from` n MEANS n FOLLOWED BY (`counting from` (n PLUS 1))"
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "spins n MEANS spins (n PLUS 1)"
  , "DECLARE Nest IS ONE OF Nest HAS inner IS A Nest"
  , "DECLARE Tree IS ONE OF Node HAS k IS A NUMBER"
  , "                                l IS A Tree"
  , "                                r IS A Tree"
  , "GIVEN n IS A NUMBER"
  , "GIVETH A Tree"
  , "`grown from` n MEANS Node n (`grown from` (n TIMES 2)) (`grown from` (n TIMES 2 PLUS 1))"
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "worked n MEANS IF n EQUALS 0 THEN 0 ELSE worked (n MINUS 1)"
  , "GIVEN n IS A NUMBER"
  , "      m IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`after work` n m MEANS IF (worked n) EQUALS 0 THEN `or zero` m ELSE 9"
  , "GIVEN ns IS A LIST OF MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`nothings in` ns MEANS"
  , "  CONSIDER ns"
  , "    WHEN EMPTY THEN 0"
  , "    WHEN n FOLLOWED BY rest THEN (IF n EQUALS NOTHING THEN 1 ELSE 0) PLUS (`nothings in` rest)"
  , "GIVEN l IS A MAYBE (LIST OF MAYBE NUMBER)"
  , "GIVETH A NUMBER"
  , "`how many are` l MEANS"
  , "  CONSIDER l"
  , "    WHEN JUST ns THEN `nothings in` ns"
  , "    OTHERWISE 0"
  , "GIVEN n IS A NUMBER"
  , "GIVETH A Nest"
  , "nests n MEANS Nest (RECORD `deeper` IS (nests (n PLUS 1)))"
  , "GIVEN n IS A NUMBER"
  , "GIVETH A LIST OF MAYBE NUMBER"
  , "many n MEANS IF n EQUALS 0 THEN EMPTY ELSE seen FOLLOWED BY (many (n MINUS 1))"
  , "GIVETH A NUMBER"
  , "refuses MEANS REFUSE \"nobody has decided this\""
  , "ASSUME `an age` IS A NUMBER"
  , "GIVEN m IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`or zero` m MEANS"
  , "  CONSIDER m"
  , "    WHEN JUST n THEN n"
  , "    WHEN NOTHING THEN 0"
  , "GIVEN m IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`or ask` m MEANS"
  , "  CONSIDER m"
  , "    WHEN JUST n THEN n"
  , "    WHEN NOTHING THEN `an age`"
  , "GIVEN m IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`or refuse` m MEANS"
  , "  CONSIDER m"
  , "    WHEN JUST n THEN n"
  , "    WHEN NOTHING THEN REFUSE \"not known yet\""
  , "GIVEN l IS A MAYBE (LIST OF NUMBER)"
  , "GIVETH A NUMBER"
  , "`first of` l MEANS"
  , "  CONSIDER l"
  , "    WHEN JUST (n FOLLOWED BY ns) THEN n"
  , "    OTHERWISE 0"
  , "GIVEN l IS A MAYBE (LIST OF NUMBER)"
  , "GIVETH A NUMBER"
  , "`last of` l MEANS"
  , "  CONSIDER l"
  , "    WHEN JUST (n FOLLOWED BY (m FOLLOWED BY ns)) THEN m PLUS 0"
  , "    OTHERWISE 0"
  , contract
  , directive
  ]

shouldSay :: Text.Text -> Text.Text -> Expectation
shouldSay said part = (part, part `Text.isInfixOf` said, said) `shouldBe` (part, True, said)

-- | The answer comes first, before the ledger.
shouldStart :: Text.Text -> Text.Text -> Expectation
shouldStart said part = (part, part `Text.isPrefixOf` said, said) `shouldBe` (part, True, said)

spec :: Spec
spec = describe "a record holds its value as it was when it was made (legalese/l4-ide#1093)" do

  it "a RECALL in a LIST, a record or a JUST answers as one recorded bare" $
    for_ [ ("seen", "IS NOTHING")
         , ("LIST seen", "IS LIST NOTHING")
         , ("LIST 1, (`or zero` seen)", "IS LIST 1, 0")
         , ("Entry \"box\" seen", "IS Entry OF \"box\", NOTHING")
         , ("JUST (LIST (Entry \"box\" seen))", "IS JUST OF (LIST Entry OF \"box\", NOTHING)") ] \ (value, held) -> do
      said <- run id (records value)
      said `shouldSay` ("COMMIT `noted` " <> held <> " [")
      said `shouldSay` "COMMIT `shipped` IS 3"

  it "a part that fails takes no answer away, and fails the same way for whoever reads it" $
    for_ [ ("LIST 1, (1 DIVIDED BY 0)", "Division by zero")
         , ("LIST 1, refuses", "nobody has decided this")
         -- on day 3 these two would answer
         , ("LIST 1, (3 DIVIDED BY (`or zero` seen))", "Division by zero")
         , ("LIST 1, (`or refuse` seen)", "not known yet") ] \ (value, why) -> do
      said <- run id (records value)
      said `shouldStart` "FULFILLED "
      said `shouldSay` why
      -- the head of the recorded list is there, and its last element fails on day 5
      first <- run id (readsBack value "`first of` (RECALL OFFICIAL's `noted`)")
      first `shouldSay` "COMMIT `read back` IS 1 ["
      final <- run id (readsBack value "`last of` (RECALL OFFICIAL's `noted`)")
      final `shouldSay` why
      Text.count "read back" final `shouldBe` 0

  it "a part that waits for a value nobody supplied asks nothing, and the run goes on" $
    for_ [ ("LIST 1, `an age`", "IS LIST 1, `an age` [")
         , ("LIST 1, (`an age` PLUS 1)", "IS LIST 1, `an age` PLUS 1 [")
         , ("LIST 1, (IF `an age` AT LEAST 18 THEN 1 ELSE 2)", "I needed to know the value of `an age`") ] \ (value, held) -> do
      said <- run id (records value)
      said `shouldStart` "FULFILLED "
      said `shouldSay` held

  it "a question that a part asked when it was recorded is asked of whoever reads it, also when a later day would answer" $ do
    let value = "LIST 1, (`or ask` seen)"
    said <- run id (records value)
    said `shouldStart` "FULFILLED "
    said `shouldSay` "COMMIT `noted` IS LIST 1, `an age` ["
    later <- run id (readsBack value "`last of` (RECALL OFFICIAL's `noted`)")
    later `shouldSay` "COMMIT `read back` IS `an age`"

  it "a RECALL in a recorded value reads for the party who records, and is checked beside another side" $ do
    -- the clerk's own record, not that of the courier who acts when the value is first needed
    let own = "PARTY Clerk MUST check WITHIN 9 HENCE (RECORD `n` IS 1 HENCE (COMMIT `all` IS (LIST (RECALL `n`)) HENCE (PARTY Courier MUST ship PROVIDED (`first is` 1 (RECALL OFFICIAL's `all`)) WITHIN 9)))"
        helper = "GIVEN n IS A NUMBER\n      l IS A MAYBE (LIST OF MAYBE NUMBER)\nGIVETH A BOOLEAN\n`first is` n l MEANS\n  CONSIDER l\n    WHEN JUST ((JUST m) FOLLOWED BY ms) THEN m EQUALS n\n    OTHERWISE FALSE\n"
    mine <- run id (module_ (helper <> "GIVETH A DEONTIC Party Action\nd MEANS " <> own) "#EVAL EVALTRACE d 0 (LIST (EVENT Clerk check 1), (EVENT Courier ship 2))")
    mine `shouldStart` "FULFILLED "
    -- one side reads the official record as the other side makes it, at one instant
    let sides = "(PARTY Clerk MUST check WITHIN 5 LEST (COMMIT `noted` IS (LIST seen) HENCE FULFILLED)) RAND (PARTY Courier MUST ship WITHIN 5 LEST (COMMIT `shipped` IS 0 HENCE FULFILLED))"
    -- and the same with the side that records first
    let other = "(PARTY Courier MUST ship WITHIN 5 LEST (COMMIT `shipped` IS 0 HENCE FULFILLED)) RAND (PARTY Clerk MUST check WITHIN 5 LEST (COMMIT `noted` IS (LIST seen) HENCE FULFILLED))"
    for_ [sides, other] \ d -> do
      clash <- run id (module_ ("GIVETH A DEONTIC Party Action\nd MEANS " <> d) "#EVAL EVALTRACE d 0 (LIST (WAITUNTIL 9))")
      clash `shouldStart` "The two sides of a RAND read each other's records"

  it "a name used in a record and by itself later says day 2 there and day 5 here, whichever is worked out first" $ do
    -- the clerk records on day 2 and looks on day 5; the parcel is shipped on day 3
    let body = "(PARTY Courier MUST ship WITHIN 14 HENCE COMMIT `shipped` IS 3 HENCE FULFILLED) RAND (PARTY Clerk MUST check WITHIN 30 HENCE COMMIT `noted` IS (LIST 1, X) HENCE (PARTY Clerk MUST sign WITHIN 30 HENCE LOOK))"
        kept = "(COMMIT `then` IS (`last of` (RECALL OFFICIAL's `noted`)) HENCE NEXT)"
        now  = "(COMMIT `now` IS X HENCE NEXT)"
        order = [ Text.replace "NEXT" (Text.replace "NEXT" "FULFILLED" b) a | (a, b) <- [(kept, now), (now, kept)] ]
        names = [ ("(`or zero` seen)", "", "")                                      -- a helper with no inputs
                , ("mine", "", "\n  WHERE mine MEANS `or zero` (RECALL OFFICIAL's `shipped`)")
                , ("mine", "LET mine BE `or zero` (RECALL OFFICIAL's `shipped`) IN ", "")
                , ("mine", "", "\n  WHERE mine MEANS `after work` 3000 (RECALL OFFICIAL's `shipped`)") ]
        events = ["(EVENT Clerk check 2)", "(EVENT Courier ship 3)", "(EVENT Clerk sign 5)"]
        list es = "(LIST " <> Text.intercalate ", " es <> ")"
        calls = [ "EVALTRACE d 0 " <> list events, "EVALTRACE (EVALTRACE d 0 " <> list (take 1 events) <> ") 2 " <> list (drop 1 events)
                , "EVALTRACE (EVALTRACE d 0 " <> list (take 2 events) <> ") 3 " <> list (drop 2 events) ]
    for_ ((,,) <$> names <*> order <*> calls) \ ((name, let_, where_), look, call) -> do
      said <- run id (module_ ("GIVETH A DEONTIC Party Action\nd MEANS " <> let_ <> Text.replace "X" name (Text.replace "LOOK" look body) <> where_) ("#EVAL " <> call))
      said `shouldStart` "FULFILLED "
      said `shouldSay` "COMMIT `then` IS 0 ["
      said `shouldSay` "COMMIT `now` IS 3 ["

  it "a RECALL that was reached too late for the check on two sides says so" $ do
    let sides value = "(PARTY Clerk MUST check WITHIN 5 LEST (COMMIT `noted` IS (LIST 1, " <> value <> ") HENCE (PARTY Clerk MUST sign WITHIN 9 HENCE (COMMIT `read back` IS (`last of` (RECALL OFFICIAL's `noted`)) HENCE FULFILLED)))) RAND (PARTY Courier MUST ship WITHIN 5 LEST (COMMIT `shipped` IS 7 HENCE FULFILLED))"
        directive = "#EVAL EVALTRACE d 0 (LIST (WAITUNTIL 9), (EVENT Clerk sign 10))"
    [soon, late, alone] <- for [("`or zero` seen", True), ("`after work` 3000 seen", True), ("`after work` 3000 seen", False)] \ (value, beside) -> do
      let whole = if beside then sides ("(" <> value <> ")") else Text.dropEnd 1 (Text.drop 1 (fst (Text.breakOn " RAND " (sides ("(" <> value <> ")")))))
      run id (module_ ("GIVETH A DEONTIC Party Action\nd MEANS " <> whole) directive)
    soon `shouldStart` "The two sides of a RAND read each other's records"
    late `shouldStart` "FULFILLED "
    late `shouldSay` "COMMIT `read back` IS 0 ["
    late `shouldSay` "Not checked: a RECALL in what the COMMIT of `noted` at "
    Text.count "Not checked" alone `shouldBe` 0

  it "a part that makes a record of its own, and is reached late, does not write over what came since" $ do
    said <- run id (module_ "GIVETH A DEONTIC Party Action\nd MEANS PARTY Clerk MUST check WITHIN 9 HENCE (COMMIT `noted` IS (LIST (spins 1), (COMMIT `shipped` IS 50)) HENCE (PARTY Courier MUST ship WITHIN 9 HENCE (COMMIT `shipped` IS 7 HENCE (PARTY Clerk MUST sign WITHIN 9 HENCE (COMMIT `read back` IS (`last of` (RECALL OFFICIAL's `noted`)) HENCE FULFILLED)))))"
      "#EVAL EVALTRACE d 0 (LIST (EVENT Clerk check 1), (EVENT Courier ship 2), (EVENT Clerk sign 3))")
    said `shouldStart` "A part of what the COMMIT of `noted` at "
    said `shouldSay` "makes a record of its own"
    Text.count "COMMIT `shipped`" said `shouldBe` 1

  it "a running total under one name adds to the one before, also when it is worked out late" $
    for_ ["0", "(`after work` 3000 seen)"] \ slow -> do
      let adds n = "COMMIT `sum` IS (LIST " <> slow <> ", (total PLUS " <> n <> "))"
      said <- run id (module_ ("GIVETH A NUMBER\ntotal MEANS `last of` (RECALL OFFICIAL's `sum`)\nGIVETH A DEONTIC Party Action\nd MEANS PARTY Clerk MUST check WITHIN 9 HENCE ("
        <> adds "1" <> " HENCE (PARTY Clerk MUST check WITHIN 9 HENCE (" <> adds "10" <> " HENCE (PARTY Clerk MUST sign WITHIN 9 HENCE (COMMIT `read back` IS total HENCE FULFILLED)))))")
        "#EVAL EVALTRACE d 0 (LIST (EVENT Clerk check 1), (EVENT Clerk check 2), (EVENT Clerk sign 3))")
      said `shouldStart` "FULFILLED "
      said `shouldSay` "COMMIT `read back` IS 11 ["

  it "a loop in a part that is worked out late is still a loop" $
    for_ ["loops", "ping"] \ name -> do
      said <- timeout 20000000 (run id (module_ "GIVETH A NUMBER\nloops MEANS loops PLUS 1\nGIVETH A NUMBER\nping MEANS pong PLUS 1\nGIVETH A NUMBER\npong MEANS ping PLUS 1"
        ("#EVAL LIST (`first of` (JUST (COMMIT `noted` IS (LIST (`after work` 3000 seen), " <> name <> ")))), (`last of` (RECALL OFFICIAL's `noted`))")))
      (Text.isPrefixOf "Infinite loop" <$> said) `shouldBe` Just True

  it "a history that grows is not gone through again at every record" $ do
    said <- timeout 20000000 (run id (module_ "GIVEN l IS A MAYBE (LIST OF NUMBER)\nGIVETH A LIST OF NUMBER\n`so far` l MEANS\n  CONSIDER l\n    WHEN JUST ns THEN ns\n    OTHERWISE EMPTY\nGIVEN n IS A NUMBER\nGIVETH A NUMBER\n`log up to` n MEANS IF n EQUALS 0 THEN 0 ELSE (COMMIT `log` IS (n FOLLOWED BY (`so far` (RECALL OFFICIAL's `log`))) HENCE (`log up to` (n MINUS 1)))"
      "#EVAL `log up to` 2000"))
    (Text.isPrefixOf "0 " <$> said) `shouldBe` Just True

  it "an #EVALTRACE shows how a recorded value came about, and is whole when a part fails or comes late" $
    for_ ["LIST 1, (1 DIVIDED BY 0)", "LIST 1, (`after work` 3000 seen)", "LIST (`after work` 3 seen), refuses", "many 250"] \ value ->
      for_ ["COMMIT `noted` IS (" <> value <> ")", "COMMIT `noted` IS (" <> value <> ") HENCE (COMMIT `again` IS (RECALL OFFICIAL's `noted`))"] \ e ->
        case checkWithImports (vfsFromList []) (module_ "" ("#EVALTRACE " <> e)) of
          Left errs -> expectationFailure (show errs)
          Right r -> do
            cfg <- resolveEvalConfig Nothing apiDefaultPolicy
            (_, results) <- execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
            let shown = Text.concat [ prettyLayout tr | res <- results, Just tr <- [res.trace] ]
            shown `shouldSatisfy` Text.isInfixOf "COMMIT \"noted\" IS"
            shown `shouldSatisfy` (not . Text.isInfixOf "trace unavailable")

  it "rules that record themselves without end end" $ do
    said <- run (\ cfg -> cfg {maxClosureApplications = Just 5000}) (records "nests 1")
    said `shouldStart` "FULFILLED "
    said `shouldSay` "showing this value took more than 1000000 steps"

  it "a value with no end is recorded, outside the run's count of steps" $ do
    endless <- run id (records "`counting from` 1")
    endless `shouldStart` "FULFILLED "
    spins <- run (\ cfg -> cfg {maxClosureApplications = Just 5000}) (records "LIST 1, (spins 1)")
    spins `shouldStart` "FULFILLED "
    spins `shouldSay` "showing this value took more than 1000000 steps"
    -- one that had read the record says which record gave up
    -- one part without an end leaves the others their answers, and many cost little more
    rest <- run id (readsBack "LIST (spins 1), 5" "`last of` (RECALL OFFICIAL's `noted`)")
    rest `shouldSay` "COMMIT `read back` IS 5 ["
    many <- timeout 20000000 (run id (records ("LIST " <> Text.intercalate ", " (replicate 60 "(spins 1)"))))
    (Text.isPrefixOf "FULFILLED " <$> many) `shouldBe` Just True
    -- a value that branches without end
    tree <- timeout 20000000 (run id (records "`grown from` 1"))
    (Text.isPrefixOf "FULFILLED " <$> tree) `shouldBe` Just True

  it "a part that takes long is worked out when it is needed, from the records there were" $ do
    -- nothing is recorded on day 2 yet, whichever comes first, the work or the RECALL;
    -- and an element after the 200th is no different
    for_ [ ("LIST 1, (`after work` 3000 seen)", "`last of` (RECALL OFFICIAL's `noted`)", "IS 0 [")
         , ("LIST (spins 1), (`after work` 30 seen)", "`last of` (RECALL OFFICIAL's `noted`)", "IS 0 [")
         , ("LIST 1, ((`or zero` seen) PLUS (`after work` 3000 seen))", "`last of` (RECALL OFFICIAL's `noted`)", "IS 0 [")
         , ("many 250", "`how many are` (RECALL OFFICIAL's `noted`)", "IS 250 [") ] \ (value, what, held) -> do
      said <- run id (readsBack value what)
      said `shouldStart` "FULFILLED "
      said `shouldSay` ("COMMIT `read back` " <> held)

  it "the body of a function and a recorded contract's clauses are left" $ do
    rule <- run id (records "Rule \"r\" (GIVEN n YIELD seen)")
    rule `shouldSay` "IS Rule OF \"r\", <function>"
    duty <- run id (records "LIST (PARTY Buyer MUST sign PROVIDED seen EQUALS NOTHING WITHIN 5)")
    duty `shouldSay` "IS LIST PARTY Buyer MUST sign PROVIDED (seen EQUALS NOTHING) WITHIN 5"
