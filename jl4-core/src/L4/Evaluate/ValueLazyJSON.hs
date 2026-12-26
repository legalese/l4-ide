{-# OPTIONS_GHC -Wno-orphans #-}
-- | ToJSON instances for the lazy evaluator's value types, used by
-- @l4 batch --json@ (via the ToJSON instances for eval results in
-- "L4.EvaluateLazy").
--
-- These are orphan instances (precedent: "L4.Instances.Serialise"): they
-- cannot live in "L4.Evaluate.ValueLazy" because the breach serializer
-- renders the obligation's action with 'prettyLayout', and "L4.Print"
-- imports "L4.Evaluate.ValueLazy".
--
-- Wire-format notes for 'ReasonForBreach':
--
-- * The field names of @deadline_missed@ follow the hand-rolled
--   @serializeBreachReason@ in jl4-service (Backend.Jl4): @eventParty@ /
--   @eventAction@ / @timestamp@ / @obligationAction@ / @deadline@, plus
--   @obligatedParty@ (which jl4-service writes on its own wire too). The tag
--   is @type@ here and @reason@ there.
--
-- * A party or an action that carries data is written in a breach as it is in
--   a result and by jl4-service: with its field names, @"pay":{"amount":1100}@
--   ('nfToJsonWithFieldNames' writes a 'ValBreached' with 'reasonToJson' and
--   its own writer of values), where the 'ToJSON' instance of the breach
--   writes them by position, @"pay":[1100]@, like the instance of any other
--   value. So the JSON written for such a value has one form, in its
--   @breached@ part and in its @result@. No @l4 batch@ row carries a breach
--   (a @#TRACE@ is left out, and an export whose result holds a @DEONTIC@ is
--   refused), so @BreachJsonSpec@ holds this. @obligationAction@ is the action
--   as the rule writes it, as text.
--
-- * For a violated prohibition (SHANT/MUST NOT with no LEST), the machine
--   reuses the violating event's timestamp as the deadline sentinel, so
--   @deadline == timestamp@ on the wire; see the Contract10 'DMustNot'
--   branch in "L4.EvaluateLazy.Machine".
--
-- * When the breach happened: @effective@, the moment it took effect (a
--   missed deadline, floored at the clock the obligation counts from; a
--   violating act's stamp; a declared breach's hand-off clock), and
--   @observed@, the moment it came to light (the stamp of the event that
--   revealed it). A declared breach evaluated outside any run, or whose hand-off
--   clock was not a number, has neither, and writes neither.
--   @serializeBreachReason@ in jl4-service writes the same two keys with the
--   same meaning.
--
-- 'nfToJsonWithFieldNames' also lives here, and is the one export: it calls
-- the 'ToJSON' instance for any value it does not write itself, so it must be
-- in the module that holds the instance.
module L4.Evaluate.ValueLazyJSON (nfToJsonWithFieldNames) where

import Base
import Data.Aeson (ToJSON(..), object, (.=))
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.Types as Aeson.Types
import qualified Base.Map as Map
import Data.Ratio (numerator, denominator)
import qualified Data.Vector as Vector

import L4.Evaluate.ValueLazy
import L4.Print (prettyLayout)
import L4.Syntax

-- | Flatten a ValCons/ValNil chain into a JSON array.
-- If the structure is not a proper list, fall back to a two-element array.
flattenList :: ToJSON a => a -> a -> Aeson.Value
flattenList x xs = case toJSON xs of
  Aeson.Array arr -> Aeson.Array (Vector.cons (toJSON x) arr)
  _               -> toJSON [toJSON x, toJSON xs]

instance ToJSON NF where
  toJSON (MkNF val) = toJSON val
  toJSON Omitted    = Aeson.Null

instance ToJSON a => ToJSON (Value a) where
  toJSON (ValNumber r)
    | denominator r == 1 = toJSON (numerator r)
    | otherwise          = toJSON (fromRational r :: Double)
  toJSON (ValString s)            = toJSON s
  toJSON (ValDate d)              = toJSON (show d)
  toJSON (ValTime t)              = toJSON (show t)
  toJSON (ValDateTime utc tz)     = object ["utc" .= utc, "timezone" .= tz]
  toJSON ValNil                   = toJSON ([] :: [Aeson.Value])
  toJSON (ValCons x xs)           = flattenList x xs
  toJSON (ValConstructor name [])
    | cname == "NOTHING"          = Aeson.Null
    | cname == "EMPTY"            = toJSON ([] :: [Aeson.Value])
    | cname == "TRUE"             = Aeson.Bool True
    | cname == "FALSE"            = Aeson.Bool False
    | otherwise                   = toJSON cname
    where cname = resolvedNameText name
  toJSON (ValConstructor name [v])
    | resolvedNameText name == "JUST" = toJSON v
  toJSON (ValConstructor name fields) = object
    [ Key.fromText (resolvedNameText name) .= toJSON fields ]
  toJSON (ValClosure{})           = toJSON ("<function>" :: Text)
  toJSON (ValObligation{})        = toJSON ("<obligation>" :: Text)
  toJSON (ValROp{})               = toJSON ("<deferred-op>" :: Text)
  toJSON (ValNullaryBuiltinFun{}) = toJSON ("<builtin>" :: Text)
  toJSON (ValUnaryBuiltinFun{})   = toJSON ("<builtin>" :: Text)
  toJSON (ValBinaryBuiltinFun{})  = toJSON ("<builtin>" :: Text)
  toJSON (ValTernaryBuiltinFun{}) = toJSON ("<builtin>" :: Text)
  toJSON (ValPartialTernary{})    = toJSON ("<partial>" :: Text)
  toJSON (ValPartialTernary2{})   = toJSON ("<partial>" :: Text)
  toJSON (ValUnappliedConstructor r) = toJSON (resolvedNameText r)
  toJSON (ValAssumed r)           = toJSON ("<assumed:" <> resolvedNameText r <> ">" :: Text)
  toJSON (ValEnvironment{})       = toJSON ("<environment>" :: Text)
  toJSON (ValBreached reason)     = object ["breached" .= toJSON reason]

-- | A value as JSON, as the 'ToJSON' instance writes it, except that a
-- constructor whose fields have names (in the map, by the constructor's
-- unique) is written with them, @{"Injury": {"days off work": 3}}@, as
-- jl4-service answers it, rather than positionally, @{"Injury": [3]}@. So an
-- answer of a type with a constructor that carries data has the form an input
-- of that type is read in. A constructor the map does not name, @LEFT@ and
-- @RIGHT@ among them, is written positionally, as the instance writes it. The
-- parties and the event's action of a breach are written the same way as the
-- rest ('reasonToJson').
nfToJsonWithFieldNames :: Map Unique [Text] -> NF -> Aeson.Value
nfToJsonWithFieldNames fields = go
 where
  go = \case
    Omitted -> Aeson.Null
    MkNF v -> value v
  value = \case
    ValCons x xs -> Aeson.Array (Vector.fromList (go x : rest xs))
    ValConstructor name [v]
      | resolvedNameText name == "JUST" -> go v
    ValConstructor name vs@(_ : _) ->
      let cname = Key.fromText (resolvedNameText name)
      in case Map.lookup (getUnique name) fields of
           Just names | length names == length vs ->
             object [ cname .= object [ Key.fromText n .= go v | (n, v) <- zip names vs ] ]
           _ -> object [ cname .= map go vs ]
    ValBreached reason -> object ["breached" .= reasonToJson go reason]
    other -> toJSON other
  -- the rest of a list, flattened; an improper tail is written as an element
  rest = \case
    MkNF ValNil -> []
    MkNF (ValCons x xs) -> go x : rest xs
    other -> [go other]

instance ToJSON a => ToJSON (ReasonForBreach a) where
  toJSON = reasonToJson toJSON

-- | A breach as JSON, with each party, action and reason written by the
-- function given. Field labels follow the constructor:
--
-- > DeadlineMissed <event party> <event action> <event timestamp>
-- >                <obligated party> <obligation action> <deadline>
--
-- (the first three describe the event that /revealed/ the deadline expiry;
-- the last three describe the obligation that was missed). The obligation's
-- action is written as the rule has it, text, whatever the function does.
-- Both kinds end with the breach's two instants, when it has them
-- ('breachTiming').
reasonToJson :: (a -> Aeson.Value) -> ReasonForBreach a -> Aeson.Value
reasonToJson write reason = object $ case reason of
  DeadlineMissed evParty evAction stamp party action deadline _ ->
    [ "type" .= ("deadline_missed" :: Text)
    , "eventParty" .= write evParty
    , "eventAction" .= write evAction
    , "timestamp" .= (fromRational stamp :: Double)
    , "obligatedParty" .= write party
    , "obligationAction" .= prettyLayout action
    , "deadline" .= (fromRational deadline :: Double)
    ]
    <> breachTiming reason
  ExplicitBreach mParty mReason _ ->
    [ "type" .= ("explicit_breach" :: Text)
    , "party" .= fmap write mParty
    , "reason" .= fmap write mReason
    ]
    <> breachTiming reason

-- | A breach's two instants: when it took effect and when it came to light
-- (see the module header). Absent for a declared breach with no instant.
breachTiming :: ReasonForBreach a -> [Aeson.Types.Pair]
breachTiming reason =
  [ "effective" .= (fromRational e :: Double) | Just e <- [breachEffective reason] ]
  <> [ "observed" .= (fromRational o :: Double) | Just o <- [breachObserved reason] ]
