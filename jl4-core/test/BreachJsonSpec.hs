{-# LANGUAGE OverloadedStrings #-}

-- | A @#TRACE@ that ends in a breach, as 'evalDirectiveResultToJsonWithFields'
-- writes it: the JSON of "L4.Evaluate.ValueLazyJSON" that @l4 batch@ puts in a
-- row's @output@ for a directive's result.
--
-- __Why here and not through @l4 batch@.__ @l4 batch@ prints a module with its
-- directives taken out ('L4.DirectiveFilter.filterIdeDirectives', a @#TRACE@
-- included) and runs the export, and an @@export@ whose result is a @DEONTIC@,
-- or any type that holds one (a record, a list, a @MAYBE@ and an @EITHER@
-- among them), is refused (@check\/export-deontic-type@), so no row of
-- @l4 batch@ gives a breach.
-- @l4 run --json@ writes a result as text. The function that writes the JSON
-- stays exported from "L4.EvaluateLazy", and this spec calls it on the results
-- of a module whose @#TRACE@s end in the two kinds of breach.
module BreachJsonSpec (spec) where

import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.ByteString.Lazy as BSL
import Data.Foldable (for_)
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Text
import Test.Hspec

import L4.API (l4EvalResultsWith)
import L4.EvaluateLazy (evalDirectiveResultToJsonWithFields)

-- | Three @#TRACE@s: a late event by a party that is a plain name, a late
-- payment by a party that carries data (an event whose action carries data
-- too), and an explicit breach by such a party.
breachSource :: Text
breachSource = Text.unlines
  [ "DECLARE Person IS ONE OF Alice, Bob, Firm HAS name IS A STRING"
  , "DECLARE Action IS ONE OF"
  , "  pay HAS amount IS A NUMBER"
  , "  ping"
  , ""
  , "payObligation MEANS"
  , "  PARTY Alice"
  , "  MUST pay 100"
  , "  WITHIN 10"
  , ""
  , "-- the event at 15 is after the deadline at 0 + 10"
  , "#TRACE payObligation AT 0 WITH"
  , "  PARTY Bob DOES ping AT 15"
  , ""
  , "-- the event's party and action are written with their field names in `breached`,"
  , "-- as they are in a `result`"
  , "#TRACE payObligation AT 0 WITH"
  , "  PARTY (Firm \"Acme\") DOES pay 1100 AT 15"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`explicit breach` MEANS BREACH BY (Firm \"Acme\") BECAUSE \"did not pay\""
  , ""
  , "#TRACE `explicit breach` AT 0 WITH"
  , "  WAITUNTIL 1"
  ]

-- | The three results, as 'Aeson.encode' writes them.
written :: IO Text
written = do
  evaluated <- l4EvalResultsWith id breachSource
  case evaluated of
    Left errors -> expectationFailure' ("the module did not check: " <> show errors)
    Right (fields, results) -> do
      length results `shouldBe` 3
      pure (Text.decodeUtf8 (BSL.toStrict (Aeson.encode (map (evalDirectiveResultToJsonWithFields fields) results))))
 where
  expectationFailure' message = expectationFailure message >> pure ""

spec :: Spec
spec = do
  traceJsonSpec
  observedSpec

traceJsonSpec :: Spec
traceJsonSpec = beforeAll written $
  describe "a #TRACE that ends in a breach, as JSON" $ do
    -- DeadlineMissed labels must follow the constructor slots: event
    -- party/action/timestamp, obligated party, obligation action, deadline
    -- (see L4.Evaluate.ValueLazyJSON).
    for_ expectedFragments \ fragment ->
      it ("writes " <> show fragment) \ out ->
        out `shouldSatisfy` (fragment `Text.isInfixOf`)
    -- The old mislabeled fields and the derived-Show AST blob must be gone.
    -- Nor may a party or an action that carries data be written by position.
    for_ forbiddenFragments \ fragment ->
      it ("does not write " <> show fragment) \ out ->
        out `shouldSatisfy` (not . (fragment `Text.isInfixOf`))

-- | A declared breach reached by a hand-off is observed at the event that
-- revealed the miss, also as an operand of a RAND (NOTE [A declared breach in
-- a RAND is observed at the revealing event] in "L4.EvaluateLazy.Machine").
observedSpec :: Spec
observedSpec =
  describe "when a declared breach was observed, as JSON" $ do
    it "is the revealing event, for a breach under a LEST and for one in a RAND under a LEST" $ do
      bs <- breachesOf observedSource
      [ (field "effective" b, field "observed" b) | b <- bs ]
        `shouldBe` replicate 2 (Just (Aeson.Number 5), Just (Aeson.Number 20))
    it "is the hand-off's own clock when no event revealed it" $ do
      bs <- breachesOf unrevealedSource
      [ (field "effective" b, field "observed" b) | b <- bs ]
        `shouldBe` [(Just (Aeson.Number 0), Just (Aeson.Number 0))]

-- | The @breached@ objects among the results of a module, in the order of its
-- directives, as 'evalDirectiveResultToJsonWithFields' writes them.
breachesOf :: Text -> IO [Aeson.Value]
breachesOf source = do
  evaluated <- l4EvalResultsWith id source
  case evaluated of
    Left errors -> expectationFailure ("the module did not check: " <> show errors) >> pure []
    Right (fields, results) -> pure
      [ b
      | r <- results
      , Just res <- [field "result" (evalDirectiveResultToJsonWithFields fields r)]
      , Just b <- [field "breached" res]
      ]

-- | A field of a JSON object.
field :: Aeson.Key -> Aeson.Value -> Maybe Aeson.Value
field k = \ case
  Aeson.Object o -> KeyMap.lookup k o
  _ -> Nothing

-- | Alice misses 5 and the one event, at 20, reveals it. The declared breach
-- her LEST reaches takes effect at 5 and is observed at 20, the revealing
-- event, both bare and as an operand of a RAND.
observedSource :: Text
observedSource = Text.unlines
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF deliver, noop"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`bare` MEANS PARTY Alice MUST deliver WITHIN 5 LEST BREACH BY Alice"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`in a RAND` MEANS PARTY Alice MUST deliver WITHIN 5 LEST (FULFILLED RAND (BREACH BY Alice))"
  , ""
  , "#TRACE `bare` AT 0 WITH"
  , "    PARTY Alice DOES noop AT 20"
  , ""
  , "#TRACE `in a RAND` AT 0 WITH"
  , "    PARTY Alice DOES noop AT 20"
  ]

-- | A breach at the top of a run is reached by no event: it takes effect at
-- the start and is observed there.
unrevealedSource :: Text
unrevealedSource = Text.unlines
  [ "DECLARE Person IS ONE OF Alice"
  , "DECLARE Action IS ONE OF noop"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`bare` MEANS BREACH BY Alice"
  , ""
  , "#TRACE `bare` AT 0 WITH"
  , "    PARTY Alice DOES noop AT 20"
  ]

expectedFragments :: [Text]
expectedFragments =
  [ "\"type\":\"deadline_missed\""
  , "\"eventParty\":\"Bob\""
  , "\"eventAction\":\"ping\""
  , "\"timestamp\":15"
  , "\"obligatedParty\":\"Alice\""
  , "\"obligationAction\":\"MUST pay 100\""
  , "\"deadline\":10"
  -- when the miss took effect (the deadline) and when it came to light (the
  -- event that revealed it)
  , "\"effective\":10"
  , "\"observed\":15"
  -- a party and an action that carry data are written with their field names,
  -- as they are in a `result`
  , "\"eventAction\":{\"pay\":{\"amount\":1100}}"
  , "\"eventParty\":{\"Firm\":{\"name\":\"Acme\"}}"
  , "\"party\":{\"Firm\":{\"name\":\"Acme\"}}"
  , "\"reason\":\"did not pay\""
  ]

forbiddenFragments :: [Text]
forbiddenFragments =
  [ "\"now\":", "\"elapsed\":", "\"limit\":", "MkAction"
  , "\"pay\":[1100]", "\"Firm\":[\"Acme\"]"
  ]
