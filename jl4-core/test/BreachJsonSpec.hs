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
spec = beforeAll written $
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

expectedFragments :: [Text]
expectedFragments =
  [ "\"type\":\"deadline_missed\""
  , "\"eventParty\":\"Bob\""
  , "\"eventAction\":\"ping\""
  , "\"timestamp\":15"
  , "\"obligatedParty\":\"Alice\""
  , "\"obligationAction\":\"MUST pay 100\""
  , "\"deadline\":10"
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
