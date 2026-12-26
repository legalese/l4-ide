-- | What happens to one input, or one field of an input, that a request
-- supplies, sends as @null@, or leaves out: the decision T3, T4 and T1b of
-- @specs\/todo\/TYPICALLY-ONE-BEHAVIOUR-SPEC.md@ rule, written once.
--
-- Three fill sites take it: the JSON decoder ('L4.EvaluateLazy.Machine',
-- which @l4 batch@ and the service's wrapper path go through), the service's
-- direct path (@jl4-service@ @Backend.Jl4@), and @l4 batch --validate-only@.
-- Their mechanisms differ (a decoder, AST root fills, a schema check), so only
-- the decision and the words for it are shared; each site says in its own
-- terms what it does with the result.
module L4.Presumption
  ( Supplied (..)
  , FillDecision (..)
  , Withheld (..)
  , NullDefault (..)
  , fillDecision
  , withheldText
  , nullRefusalText
  , UnknownName (..)
  , unknownNamesText
  , unrecognisedMessage
  , nearestName
  , nearbyName
  , editDistance
  , requestRecordName
  , couldNotDecodeText
  , choiceExpectation
  , choiceNameMiss
  ) where

import Control.Monad (guard)
import Data.List (sortOn)
import Data.Maybe (isJust, listToMaybe)
import Data.Text (Text)
import qualified Data.Text as Text

-- | What a request said about an input or a field: nothing (the key is
-- absent), "not known" (@null@, or @{}@, which T3 reads as @null@), or a
-- value. The 'Text' is how the not-known was spelled, for the message.
data Supplied v
  = Absent
  | SuppliedNull Text
  | Supplied v

-- | What a fill site does with one input or field.
data FillDecision d
  = UseValue
    -- ^ a value was supplied
  | UseDefault d
    -- ^ absent, with a declared @TYPICALLY@, presumption on (T1b: a declared
    -- default wins over the MAYBE fallback)
  | UseNothing
    -- ^ absent, a MAYBE with no default, presumption on (D7.3)
  | NullIsNothing
    -- ^ @null@ on a MAYBE: a value, not an omission
  | RefuseMissing Withheld
    -- ^ absent, and nothing fills it
  | RefuseNull Text NullDefault
    -- ^ not known (spelled as the 'Text') on a non-MAYBE; the 'NullDefault'
    -- says whether it has a default it may not take, and whether leaving the
    -- input out would take it (T3)

-- | What a refusal of a not-known value says about the input's @TYPICALLY@
-- default. The refusal may point at leaving the input out only where that would
-- take the default, which is only so while presumption is soft: under hard an
-- input left out is refused too (documentation review, round 1, C10).
data NullDefault
  = NoDefaultToTake
    -- ^ the input has no default
  | LeavingOutTakesIt
    -- ^ it has one, and presumption is soft: leaving the input out takes it
  | LeavingOutRefusedToo
    -- ^ it has one, and presumption is hard: leaving the input out is refused

-- | Why an absent input is refused, beyond "nothing supplies it".
data Withheld
  = NothingWithheld
    -- ^ it has no default and is not a MAYBE
  | DefaultWithheld
    -- ^ presumption is off, so its @TYPICALLY@ is not used (T4)
  | MaybeWithheld
    -- ^ presumption is off, so a MAYBE is not NOTHING (T1b)

-- | The decision. @isMaybe@ must be decided on the type with its synonyms
-- expanded, so that a synonym for MAYBE keeps its fallback.
fillDecision :: Bool -> Bool -> Maybe d -> Supplied v -> FillDecision d
fillDecision presume isMaybe mDefault = \ case
  Supplied _ -> UseValue
  SuppliedNull spelling
    | isMaybe   -> NullIsNothing
    | otherwise -> RefuseNull spelling $ case mDefault of
        Nothing -> NoDefaultToTake
        Just _ | presume   -> LeavingOutTakesIt
               | otherwise -> LeavingOutRefusedToo
  Absent
    | presume, Just d <- mDefault -> UseDefault d
    | presume, isMaybe            -> UseNothing
    | isJust mDefault             -> RefuseMissing DefaultWithheld
    | isMaybe                     -> RefuseMissing MaybeWithheld
    | otherwise                   -> RefuseMissing NothingWithheld

-- | What a "missing" refusal adds after its own lead phrase.
withheldText :: Withheld -> Text
withheldText = \ case
  NothingWithheld -> ""
  DefaultWithheld -> " (it has a TYPICALLY default, but presumption is hard, so the default is not used)"
  MaybeWithheld   -> " (a MAYBE left out is NOTHING only while presumption is soft)"

-- | The refusal of a not-known value on a non-MAYBE, after the thing's name
-- (@Field 'x' …@, @Parameter 'x': …@).
nullRefusalText :: Text -> NullDefault -> Text
nullRefusalText spelling hasDefault =
  "is " <> spelling <> ", which means the value is not known"
    <> case hasDefault of
         NoDefaultToTake      -> ": supply a value"
         LeavingOutTakesIt    -> ", and that never takes the TYPICALLY default: supply a value, or leave it out to use the default"
         LeavingOutRefusedToo -> ", and that never takes the TYPICALLY default: supply a value (leaving it out is refused too, because presumption is hard)"

-- | Why a name that matches no input is being reported: what the report
-- adds after the names, which is the reason this request is refused or
-- warned of, and that depends on the situation.
--
-- The first is the old refusal, where an input left out takes its default;
-- the second and third are from legalese\/l4-ide#1390: with presumption hard, a
-- name that matches no input is refused wherever it is; with it soft, where
-- nothing takes a default, the answer is the one it always was and the name
-- is warned of. The second and third are assumed, not ruled, 2026-12-26 (GM,
-- for Meng; decided by Claude, pending Meng's review): specs\/todo\/TYPICALLY-ONE-BEHAVIOUR-SPEC.md §4.1.
data UnknownName
  = UnknownRefusedForDefault
    -- ^ soft, and something left out beside it takes its @TYPICALLY@ default:
    -- refused, in case it misspells the one left out (review M1)
  | UnknownRefusedHard
    -- ^ hard: refused, wherever it is
  | UnknownIgnored
    -- ^ soft, and nothing takes a default: ignored, and this is the warning
  deriving stock (Eq, Show)

-- | The report of names that match no input, one wording for every surface
-- that reports them (@l4 batch@, @l4 batch --validate-only@, the decision
-- service's two evaluation paths, and the JSON decoder's record fields). The
-- @noun@ is what the surface calls one (@field@, @parameter@).
--
-- Each name comes with the declared one it may misspell ('nearestName' or
-- 'nearbyName'), both as the message should show them (a path, for a field).
-- The wording of 'UnknownRefusedForDefault' is the refusal of review M1
-- (decided overnight 2026-10-02, pending Meng's review: spec §4.1): a
-- misspelled key used to be loud, because the input it misspelled was then
-- missing; once that input has a default, ignoring the key makes the
-- misspelling take the default with status success. So where a default is
-- filled, a name that matches nothing is refused, naming it and the nearest
-- declared name.
unknownNamesText :: UnknownName -> Text -> [(Text, Maybe Text)] -> Text
unknownNamesText reason noun names =
  "Unknown " <> noun <> (case names of [_] -> ""; _ -> "s") <> " "
    <> Text.intercalate ", " (map one names)
    <> ". " <> case reason of
         UnknownRefusedForDefault ->
           "Something left out beside it takes its TYPICALLY default, so a name"
             <> " that matches nothing is refused rather than ignored, in case it misspells"
             <> " the one left out"
         UnknownRefusedHard ->
           "Presumption is hard, so a name that matches no input is refused rather than ignored"
         UnknownIgnored ->
           "A name that matches no input is ignored, and the answer does not use it."
             <> " Presumption hard refuses such a name"
  where
    one (k, near) = "'" <> k <> "'" <> maybe "" (\ n -> " (did you mean '" <> n <> "'?)") near

-- | The refusal of names that match nothing a request may supply, in an
-- object where something left out took its default (review M1): 'unknownNamesText'
-- with 'UnknownRefusedForDefault'. Where none is left out and presumption is
-- soft, an unknown name is ignored, as before (Postel), and warned of.
unrecognisedMessage :: Text -> [(Text, Maybe Text)] -> Text
unrecognisedMessage = unknownNamesText UnknownRefusedForDefault

-- | The declared name nearest to an unknown one, by edit distance ignoring
-- case; the earlier-declared on a tie. 'Nothing' only when nothing is declared.
nearestName :: Text -> [Text] -> Maybe Text
nearestName k candidates =
  fst <$> listToMaybe (sortOn snd [ (c, editDistance (Text.toLower k) (Text.toLower c)) | c <- candidates ])

-- | 'nearestName', when it is close: within two edits, or a third of the
-- unknown name's length if that is more, and fewer edits than either name has
-- letters, so that a short name is never "near" an input that is as short, as
-- every two-letter name is within two edits of every one-letter input (the
-- second bound is round 2 of legalese\/l4-ide#1390, decided by Claude
-- 2026-12-26, pending Meng's review). The refusal of review M1 names the
-- nearest declared name whatever its distance, because it is made only where
-- an input was left out, and that input is then very likely what the name
-- misspells. A name that matches no input at all is as often a label the
-- case carries (an @id@ column) or an input the rule no longer has, and
-- "did you mean" for it is noise (decided by Claude 2026-12-26, pending
-- Meng's review: the report of legalese\/l4-ide#1390 uses this one).
nearbyName :: Text -> [Text] -> Maybe Text
nearbyName k candidates = do
  n <- nearestName k candidates
  let distance = editDistance (Text.toLower k) (Text.toLower n)
  guard (distance <= max 2 (Text.length k `div` 3) && distance < min (Text.length k) (Text.length n))
  pure n

editDistance :: Text -> Text -> Int
editDistance a b = last (foldl' step [0 .. length bs] (Text.unpack a))
  where
    bs = Text.unpack b
    step prev x = case prev of
      p : ps -> scanl (cell x) (p + 1) (zip3 bs prev ps)
      []     -> []
    cell x left (y, diag, up) = minimum [left + 1, up + 1, diag + (if x == y then 0 else 1)]

-- | The record the request's own arguments are decoded into, by every
-- wrapper that decodes them (@l4 batch@'s and the service's). The decoder
-- treats a decode at this type as the REQUEST's (T4b: the presumption switch
-- reaches only what a request can supply) when the evaluation says it has one
-- ('L4.EvaluateLazy.EvalConfig'.@requestRecord@).
requestRecordName :: Text
requestRecordName = "InputArgs"

-- | The message of a JSON value that a decode cannot make into a type, as the
-- evaluator's decoder says it and as @l4 batch --validate-only@ says it of a
-- row the run would refuse (smucclaw/l4-ide#1086): the JSON as written, the
-- type, where it sits (@ for field 'l.payer'@, or nothing at the root), and
-- why.
couldNotDecodeText :: Text -> Text -> Text -> Text -> Text
couldNotDecodeText json typeName atField why =
  "Could not decode " <> json <> " as " <> typeName <> atField <> ": " <> why

-- | What a value of a choice type is given as in JSON, for 'couldNotDecodeText':
-- the constructors without fields, by name, and those with fields, which
-- cannot be given at all.
choiceExpectation :: Text -> [Text] -> [Text] -> Text
choiceExpectation typeName withoutFields withFields = case (withoutFields, withFields) of
  ([], [])  -> typeName <> " has no constructor that JSON input can name."
  ([], _)   -> "every constructor of " <> typeName <> " has fields (" <> commas withFields
                 <> "), and a constructor with fields cannot be given as JSON input."
  (_, [])   -> "expected a string naming one of: " <> commas withoutFields <> "."
  (_, _)    -> "expected a string naming one of: " <> commas withoutFields
                 <> ". A constructor with fields (" <> commas withFields
                 <> ") cannot be given as JSON input."
  where commas = Text.intercalate ", "

-- | Why a JSON string is not a value of a choice type, for 'couldNotDecodeText'.
choiceNameMiss :: Text -> Text -> [Text] -> [Text] -> Text
choiceNameMiss typeName name withoutFields withFields
  | name `elem` withFields =
      name <> " has fields, and a constructor with fields cannot be given as JSON input"
        <> if null withoutFields
             then "."
             else "; expected a string naming one of: " <> Text.intercalate ", " withoutFields <> "."
  | otherwise =
      "it names no constructor of " <> typeName <> "; "
        <> choiceExpectation typeName withoutFields withFields
