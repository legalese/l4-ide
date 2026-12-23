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
-- * The field vocabulary of @deadline_missed@ deliberately matches the
--   hand-rolled @serializeBreachReason@ in jl4-service (Backend.Jl4), so the
--   two wire surfaces stay convergent: @eventParty@ / @eventAction@ /
--   @timestamp@ / @obligationAction@ / @deadline@, plus @obligatedParty@
--   (which jl4-service dropped on its own wire until 2026-09-15).
--
-- * For a violated prohibition (SHANT/MUST NOT with no LEST), the machine
--   reuses the violating event's timestamp as the deadline sentinel, so
--   @deadline == timestamp@ on the wire; see the Contract10 'DMustNot'
--   branch in "L4.EvaluateLazy.Machine".
--
-- * The blame set (R-T3, EVERY-EACH-QUANTIFIER-SPEC §6.1, built 2026-09-15;
--   per-entry detail and no dedup RULED the same day): a breach names every
--   obligation that failed. The wire stays additive over the one-party form:
--
--     - the scalars @obligatedParty@ \/ @obligationAction@ \/ @deadline@ (and
--       @party@ \/ @reason@ for an explicit breach) describe the ANCHOR — the
--       failure the breach's time comes from — so they are one coherent
--       obligation, and for a single obligation's breach exactly what the
--       old wire carried. (The brief said "the head"; the head is the
--       anchor only for a left-anchored compound, and a head party beside
--       the anchor's action and deadline named an obligation nobody had —
--       measured on the first build, spec §6.1.1.)
--     - @obligatedParties@ \/ @parties@: every party named, in operand \/
--       roll order, WITH duplicates; an entry naming nobody adds nothing.
--     - @failures@: one object per failed obligation, in the same order —
--       @{"type":"deadline_missed","party","action","deadline"}@ or
--       @{"type":"explicit_breach","party","reason"}@ (@null@ where absent).
--     - @anchor@: the index into @failures@ of the anchoring failure.
--
-- * When the breach happened (SEESAW, EVERY-EACH-QUANTIFIER-SPEC §6.1.2,
--   built 2026-10-09), additive again:
--
--     - each failure object gains @effective@ (when it took effect: a missed
--       deadline, never earlier than the obligation's own arming; a
--       violating act's stamp; a declared breach's hand-off clock) and
--       @observed@ (the stamp of the event that revealed it), both absent
--       for a declared breach evaluated outside any run;
--     - the breach gains the compound's @effective@ instant (the earliest of
--       its operands' for @RAND@ and a barrier, the latest for @ROR@, worked
--       out along the operand tree), its @observed@ instant (the earliest
--       observation among the decisive failures), and @decisive@: the
--       indices into @failures@ of the failures that fix the effective
--       instant, in ascending order, the anchor's included. Several are
--       decisive when they took effect at one instant; which operand was
--       written first decides none of this.
--
-- * A party or an action that carries data is written in a breach as it is
--   elsewhere in a result, with its field names, @"pay":{"amount":1100}@
--   ('nfToJsonWithFieldNames' writes a 'ValBreached' with 'reasonToJson' and
--   its own writer of values), where the 'ToJSON' instance of the breach
--   writes it by position, @"pay":[1100]@, like the instance of any other
--   value. That covers the event's @eventParty@ \/ @eventAction@, the
--   anchor's @obligatedParty@ (or @party@ for an explicit breach), every
--   entry of @obligatedParties@ \/ @parties@, and each failure's @party@. So
--   @l4 batch@ writes such a value in one form, inside a breach or outside
--   one. @obligationAction@ and a failure's @action@ stay text, the action
--   printed with 'prettyLayout', whichever writer is used. A @reason@ goes
--   through the same writer, but it is a STRING, so the writer changes
--   nothing there.
module L4.Evaluate.ValueLazyJSON (nfToJsonWithFieldNames) where

import Base
import qualified Base.Map as Map
import Data.Aeson (ToJSON(..), object, (.=))
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.Types as Aeson.Types
import qualified Data.List.NonEmpty as NE
import Data.Ratio (numerator, denominator)
import Data.Time.Format.ISO8601 (iso8601Show)
import qualified Data.Vector as Vector

import L4.Evaluate.ValueLazy
import L4.Print (prettyLayout)
import L4.Syntax

-- | Get the constructor name as Text from a Resolved name.
resolvedNameText :: Resolved -> Text
resolvedNameText = rawNameToText . rawName . getOriginal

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
  -- A string, like a DATE and a TIME above: the instant as RFC 3339 in UTC
  -- (@2026-01-31T10:30:00Z@), the one text every writer of a DATETIME uses
  -- (W1, option B). It was an object, @{"utc": ..., "timezone": ...}@, which
  -- neither @l4 batch@ nor JSONDECODE reads back (smucclaw/l4-ide#1085).
  toJSON (ValDateTime utc _tz)    = toJSON (iso8601Show utc)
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
  toJSON (ValQuantified{})        = toJSON ("<quantified-obligation>" :: Text)
  toJSON (ValNullaryBuiltinFun{}) = toJSON ("<builtin>" :: Text)
  toJSON (ValUnaryBuiltinFun{})   = toJSON ("<builtin>" :: Text)
  toJSON (ValBinaryBuiltinFun{})  = toJSON ("<builtin>" :: Text)
  toJSON (ValConnective{})        = toJSON ("<function>" :: Text)
  toJSON (ValTernaryBuiltinFun{}) = toJSON ("<builtin>" :: Text)
  toJSON (ValPartialTernary{})    = toJSON ("<partial>" :: Text)
  toJSON (ValPartialTernary2{})   = toJSON ("<partial>" :: Text)
  toJSON (ValUnappliedConstructor r) = toJSON (resolvedNameText r)
  toJSON (ValAssumed r _)         = toJSON ("<assumed:" <> resolvedNameText r <> ">" :: Text)
  toJSON (ValTerm t)              = toJSON ("<unknown:" <> prettyLayout t <> ">" :: Text)
  toJSON (ValEnvironment{})       = toJSON ("<environment>" :: Text)
  toJSON (ValBreached reason)     = object ["breached" .= toJSON reason]
  toJSON (ValHeld answer _)       = toJSON answer

-- | A value as JSON, as the 'ToJSON' instance writes it, except that a
-- constructor whose fields have names (in the map, by the constructor's
-- unique) is written with them, @{"Injury": {"days off work": 3}}@, as
-- jl4-service answers it, rather than positionally, @{"Injury": [3]}@. So an
-- answer of a type with a constructor that carries data has the form an input
-- of that type is read in. A constructor the map does not name, @LEFT@ and
-- @RIGHT@ among them, is written positionally, as the instance writes it. The
-- parties and the event's action of a breach are written the same way as the
-- rest ('reasonToJson').
--
-- (From legalese/l4-ide#779 on `main`, where it sits in
-- "L4.Evaluate.ValueLazy" beside the instance; here the instance is in this
-- module, so the function is too.)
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
    ValBreached reason -> object [ "breached" .= reasonToJson go reason ]
    ValHeld answer _ -> value answer
    other -> toJSON other
  -- the rest of a list, flattened; an improper tail is written as an element
  rest = \case
    MkNF ValNil -> []
    MkNF (ValCons x xs) -> go x : rest xs
    other -> [go other]

instance ToJSON a => ToJSON (Failure a) where
  toJSON = failureToJson toJSON

-- | A failure as JSON, with its party and its reason written by the function
-- given (see 'reasonToJson'; a reason is a STRING, so the function changes
-- nothing there). Its action is text, printed with 'prettyLayout', whatever
-- the function does.
failureToJson :: (a -> Aeson.Value) -> Failure a -> Aeson.Value
failureToJson write = \case
  MissedDeadline party action deadline t -> object $
    [ "type" .= ("deadline_missed" :: Text)
    , "party" .= write party
    , "action" .= prettyLayout action
    , "deadline" .= (fromRational deadline :: Double)
    ] <> timingFields t
  DeclaredBreach mParty mReason mt -> object $
    [ "type" .= ("explicit_breach" :: Text)
    , "party" .= fmap write mParty
    , "reason" .= fmap write mReason
    ] <> foldMap timingFields mt

-- | A failure's two instants (SEESAW): see the module header.
timingFields :: Timing a -> [Aeson.Types.Pair]
timingFields t =
  [ "effective" .= (fromRational t.effective :: Double)
  , "observed" .= (fromRational t.observed :: Double)
  ]

instance ToJSON a => ToJSON (ReasonForBreach a) where
  toJSON = reasonToJson toJSON

-- | A breach as JSON, with each party, the event's action and each reason
-- written by the function given: 'toJSON' for the instance, which writes a value that carries
-- data by position, and the field-named writer of 'nfToJsonWithFieldNames' for
-- @l4 batch@.
--
-- Ruled by Meng 2026-12-19: a breach writes a party and an action that carry data with their field names, as a result does.
--
-- Field labels follow the constructor:
--
-- > DeadlineMissed <event party> <event action> <event timestamp> <blame>
--
-- (the first three describe the event that /revealed/ the anchoring deadline
-- expiry; the scalars below describe the anchoring obligation; the arrays
-- describe every failure — see the module header). The obligation's action is
-- text, printed with 'prettyLayout', whatever the function does.
reasonToJson :: (a -> Aeson.Value) -> ReasonForBreach a -> Aeson.Value
reasonToJson write = \case
  DeadlineMissed evParty evAction stamp blame -> object $
    [ "type" .= ("deadline_missed" :: Text)
    , "eventParty" .= write evParty
    , "eventAction" .= write evAction
    , "timestamp" .= (fromRational stamp :: Double)
    ]
    <> case blame.anchor of
      MissedDeadline party action deadline _ ->
        [ "obligatedParty" .= write party
        , "obligationAction" .= prettyLayout action
        , "deadline" .= (fromRational deadline :: Double)
        ]
      -- unreachable by construction (a DeadlineMissed is anchored at a
      -- missed deadline); still a well-formed object rather than a crash
      DeclaredBreach mParty mReason _ ->
        [ "obligatedParty" .= fmap write mParty
        , "reason" .= fmap write mReason
        ]
    <> blameFields write "obligatedParties" blame
  ExplicitBreach blame -> object $
    [ "type" .= ("explicit_breach" :: Text) ]
    <> case blame.anchor of
      DeclaredBreach mParty mReason _ ->
        [ "party" .= fmap write mParty
        , "reason" .= fmap write mReason
        ]
      -- unreachable by construction, as above
      MissedDeadline party action deadline _ ->
        [ "party" .= write party
        , "obligationAction" .= prettyLayout action
        , "deadline" .= (fromRational deadline :: Double)
        ]
    <> blameFields write "parties" blame

-- | The array fields every breach carries: the parties (under the given
-- key), the failures, and the anchor's index. Each party is written by the
-- function given, and each failure by 'failureToJson' with it.
blameFields :: (a -> Aeson.Value) -> Key.Key -> Blame a -> [Aeson.Types.Pair]
blameFields write partiesKey blame =
  [ partiesKey .= map write (blameParties blame)
  , "failures" .= map (failureToJson write) (NE.toList (blameList blame))
  , "anchor" .= anchorIndex blame
  , "decisive" .= decisiveIndices blame
  ]
  <> maybe [] (\ e -> [ "effective" .= (fromRational e :: Double) ]) (breachEffective blame)
  <> maybe [] (\ o -> [ "observed" .= (fromRational o :: Double) ]) (breachObserved blame)
  -- card S2 (condition 1): only a provisional breach carries the key
  <> [ "provisional" .= True | blame.provisional ]
