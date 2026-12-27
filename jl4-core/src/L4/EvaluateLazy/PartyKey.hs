-- | Whose ledger a party's is (legalese/l4-ide#1162).
--
-- A ledger is filed under a text. For a party that is a record or a list that text
-- was the value as far as it had been evaluated, so it held the heap address of each
-- field, and @Person "Ann"@ written in two places had two ledgers. The text is now
-- made of the whole value: two parties have one ledger exactly when @EQUALS@ says
-- that they are equal, which is also when an act of one discharges a duty of the other.
module L4.EvaluateLazy.PartyKey
  ( Parties (..)
  , noParties
  , knownParty
  , formOf
  , partyKey
  , partyKeyIn
  , hasNoEquality
  , mightBeSame
  , undecided
  , isUnknown
  , readWhole
  , maximumPartyParts
  ) where

import Base
import qualified Base.Map as Map
import qualified Base.Text as Text
import Data.Ratio (denominator, numerator)
import qualified Data.Scientific as Sci
import Data.Time (UTCTime (..))
import L4.Evaluate.ValueLazy
import L4.Print (prettyLayout)
import L4.Syntax

-- | The parties whose key has been worked out.
data Parties = MkParties
  { forms   :: !(Map Text (Value NF))
  , unsure  :: !Bool
    -- ^ is there one with a part nobody supplied? Then two that are written
    -- differently may be one ('mightBeSame')
  }

noParties :: Parties
noParties = MkParties Map.empty False

knownParty :: Text -> Value NF -> Parties -> Parties
knownParty key form ps
  | Map.member key ps.forms = ps
  | otherwise = MkParties (Map.insert key form ps.forms) (ps.unsure || hasUnknownPart form)

-- | The party a ledger is filed under. A party that is a text is its own key and is
-- not looked up before it is known, so a key nobody registered is that text.
formOf :: Text -> Parties -> Value NF
formOf key ps = Map.findWithDefault (ValString key) key ps.forms

-- | The text a party's ledger is filed under, among the parties known: its 'partyKey',
-- with a number after it if that is the text of another. That takes a part nobody
-- supplied: two sections may each have an input of one name.
partyKeyIn :: Parties -> Value NF -> Text
partyKeyIn ps whole = fromMaybe key (find free (key : [ key <> " (" <> Text.textShow n <> ")" | n <- [2 :: Int ..] ]))
  where
    key    = partyKey whole
    free k = not (hasUnknownPart whole) || maybe True (maybe False null . mightBeSame whole) (Map.lookup k ps.forms)

-- | The text of a party.
partyKey :: Value NF -> Text
partyKey = \ case
  ValString t -> t
  v -> prettyLayout (inUtc v) <>
    if all printsWhole (parts v) then "" else " (exactly " <> Text.intercalate ", " (mapMaybe exactly (parts v)) <> ")"
  where
    -- a number prints through a 'Double' ('prettyRatio'), and a time of a day to the
    -- second, so two can print alike. Then every one the party holds is said, in order
    printsWhole = \ case
      ValNumber r     -> denominator r == 1 || toRational (Sci.fromFloatDigits (fromRational r :: Double)) == r
      ValDateTime u _ -> let s = toRational u.utctDayTime in denominator s == 1
      _               -> True
    exactly = \ case
      ValNumber r     -> Just (Text.textShow (numerator r) <> "/" <> Text.textShow (denominator r))
      ValDateTime u _ -> Just (Text.textShow u)
      _               -> Nothing
    -- @EQUALS@ compares two such values by the instant, not by the zone
    inUtc = \ case
      ValDateTime u _ -> ValDateTime u "UTC"
      v               -> fmap (\ case { MkNF w -> MkNF (inUtc w); Omitted -> Omitted }) v

-- | A value and everything in it.
parts :: Value NF -> [Value NF]
parts value = go value []
  where go v rest = v : foldr (\ x more -> case x of { MkNF w -> go w more; Omitted -> more }) rest v

-- | Does the party hold something @EQUALS@ cannot compare, such as a function?
hasNoEquality :: Value NF -> Bool
hasNoEquality = any (\ case
  ValNumber {}      -> False
  ValString {}      -> False
  ValDate {}        -> False
  ValTime {}        -> False
  ValDateTime {}    -> False
  ValNil            -> False
  ValCons {}        -> False
  ValConstructor {} -> False
  ValAssumed {}     -> False
  ValTerm {}        -> False
  _                 -> True) . parts

-- | Does something in the party wait for a value nobody supplied? A party that is
-- itself such a value goes by its name, and two names are two parties.
hasUnknownPart :: Value NF -> Bool
hasUnknownPart v = not (isUnknown v) && any isUnknown (parts v)

isUnknown :: Value NF -> Bool
isUnknown = \ case
  ValAssumed {} -> True
  ValTerm {}    -> True
  _             -> False

-- | Could two parties turn out to be one? 'Nothing' if what is known of them differs,
-- and otherwise the values nobody supplied that decide it; none if they are equal.
-- A party that is only a name differs from every other ('hasUnknownPart').
mightBeSame :: Value NF -> Value NF -> Maybe [Value NF]
mightBeSame party other
  | isUnknown party || isUnknown other = Nothing
  | otherwise                          = undecided party other

undecided :: Value NF -> Value NF -> Maybe [Value NF]
undecided v w = case (v, w) of
  (ValAssumed r _, ValAssumed s _) | getUnique r == getUnique s -> Just []
  (ValTerm t, ValTerm u) | t == u          -> Just []
  _ | isUnknown v                          -> Just [v]
    | isUnknown w                          -> Just [w]
  (ValNumber a, ValNumber b)               -> same (a == b)
  (ValString a, ValString b)               -> same (a == b)
  (ValDate a, ValDate b)                   -> same (a == b)
  (ValTime a, ValTime b)                   -> same (a == b)
  (ValDateTime a _, ValDateTime b _)       -> same (a == b)
  (ValNil, ValNil)                         -> Just []
  (ValCons a as, ValCons b bs)             -> both [(a, b), (as, bs)]
  (ValConstructor c as, ValConstructor d bs)
    | getUnique c == getUnique d, length as == length bs -> both (zip as bs)
  _                                        -> Nothing
  where
    same b = if b then Just [] else Nothing
    both ps = concat <$> traverse field ps
    field = \ case
      (MkNF a, MkNF b) -> undecided a b
      _                -> Nothing

-- | A value with everything in it, if all of it has been evaluated and it has no more
-- than 'maximumPartyParts'. Evaluates nothing.
readWhole :: WHNF -> IO (Maybe (Value NF))
readWhole value = do
  seen <- newIORef (0 :: Int)
  let go v = sequenceA <$> traverse field v
      field rf = do
        n <- readIORef seen
        writeIORef seen $! n + 1
        if n > maximumPartyParts then pure Nothing else readIORef rf.pointer >>= \ case
          WHNF w           -> fmap MkNF <$> go w
          WHNFWhen _ w _ _ -> fmap MkNF <$> go w
          Unevaluated {}   -> pure Nothing
  go value

-- | How many parts a party may have. One that has no end, such as a list that holds
-- itself, would otherwise be read for ever.
maximumPartyParts :: Int
maximumPartyParts = 1000000
