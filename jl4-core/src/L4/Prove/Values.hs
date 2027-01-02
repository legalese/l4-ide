{-# LANGUAGE PatternSynonyms, ViewPatterns #-}
-- | Values: from a solver's model back to L4, and the sample points at which
-- the evaluator checks a proof or looks for an input.
--
-- A value of a type the solver is told nothing about ('SOther') has no L4
-- expression to stand for it, so it is a @REFUSE@ that says so ('noValue').
-- Nothing is lost where no rule reads it; where one does, the evaluator says
-- so, and what it was asked is left open.
module L4.Prove.Values
  ( liftModelValue
  , showValue
  , simplerValues
  , nearerYears
  , movable
  , isPlain
  , readsNoValue
  , SampleValue (..)
  , constructorNumbers
  , proofSamples
  , proofSampleValues
  , isClock
  , clockAt
  , sampleValues
  , tooLargeConstructors
  , usableConstructors
  , sameSymbol
  ) where

import Base
import qualified Data.IntSet as IntSet
import qualified Data.Map.Lazy as MapLazy
import qualified Data.Map.Strict as Map
import qualified Data.Sequence as Seq
import qualified Data.Set as Set
import Data.Functor ((<&>))
import Data.Functor.Const (Const (..))
import Data.Ord (Down (..), comparing)
import Data.Ratio (denominator, numerator)
import qualified Data.Text as Text
import qualified Data.Time as Time
import qualified Data.Time.Zones as TZ

import L4.Annotation (emptyAnno)
import L4.Print (prettyLayout, tryLoadTZPure)
import L4.Prove.Calendar (dayOfSerial, serialOfDay, serialOfTime, timeOfSerial)
import L4.Prove.Lower
import L4.Prove.Sample
import L4.Prove.Smt
import L4.Syntax
import L4.Utils.Calendar (calendarDay)
import qualified L4.TypeCheck.Environment as TC

----------------------------------------------------------------------------
-- From solver values back to L4
----------------------------------------------------------------------------

-- | Turn a @get-value@ value into an L4 expression the evaluator can be given.
liftModelValue :: Obligation -> Sort -> SExpr -> Either Text (Expr Resolved)
liftModelValue ob srt0 = goV srt0 . withoutLets Map.empty
 where
  goV srt' v = case (srt', v) of
    (SBool, Atom "true")  -> Right (App emptyAnno TC.trueRef [])
    (SBool, Atom "false") -> Right (App emptyAnno TC.falseRef [])
    (SReal, _) -> numeral <$> rational v
    (SDate, _) -> dateValue . floor <$> rational v
    (SText, _) | ob.obTextOrder -> text <$> (textAt ob.obTexts =<< rational v)
               | otherwise -> textValue ob.obTexts <$> rational v
    (SOther "TIME", _) -> rational v >>= \n -> maybe (Left ("the solver takes " <> unwritten n)) Right (timeOfClock n)
    (SOther "DATETIME", _) -> rational v >>= \n -> maybe (Left "the solver takes a moment that cannot be written") Right (momentValue ob.obZone n)
    (SOther t, _) -> Right (noValue t)
    (SData _ _, SList [Atom "as", c, _]) -> goV srt' c
    (SData _ _, SList (SList [Atom "as", c, _] : xs)) -> goV srt' (SList (c : xs))
    (SData _ _, Atom c) -> ctor srt' c []
    (SData _ _, SList (Atom c : xs)) -> ctor srt' c xs
    _ -> Left ("cannot read the model value " <> renderSExpr v)
  rational v = maybe (Left ("model value not a rational: " <> renderSExpr v)) Right (readRational v)
  -- A solver may print a symbol without the bars it was declared with; in
  -- SMT-LIB @|s|@ and @s@ are one symbol when @s@ needs no quoting.
  ctor s c xs = case [ cd | cd <- Map.findWithDefault [] s ob.obDatatypes, sameSymbol cd.cdSymbol c ] of
    [cd] | length xs == length cd.cdFields -> buildValue cd.cdResolved <$> zipWithM goV cd.cdFields xs
    _ -> Left ("cannot read the model value " <> c)

-- | A value with the names z3 gives its repeated parts written out.
withoutLets :: Map Text SExpr -> SExpr -> SExpr
withoutLets names = \case
  Atom a -> Map.findWithDefault (Atom a) a names
  SList [Atom "let", SList binds, body] ->
    withoutLets (Map.fromList [ (n, withoutLets names x) | SList [Atom n, x] <- binds ] <> names) body
  SList xs -> SList (map (withoutLets names) xs)

sameSymbol :: Text -> Text -> Bool
sameSymbol a b = Text.dropAround (== '|') a == Text.dropAround (== '|') b

numeral :: Rational -> Expr Resolved
numeral = Lit emptyAnno . NumericLit emptyAnno

text :: Text -> Expr Resolved
text = Lit emptyAnno . StringLit emptyAnno

-- | A date by its serial number.
dateValue :: Integer -> Expr Resolved
dateValue n = App emptyAnno TC.dateFromDMYRef (map (numeral . fromInteger) [toInteger d, toInteger m, y])
 where
  (y, m, d) = Time.toGregorian (dayOfSerial n)

-- | Whether this input is what the clock says, NOW or TODAY.
isClock :: FreeVar -> Bool
isClock fv = fv.fvUnique `elem` [TC.nowSerialUnique, TC.todaySerialUnique]

-- | The time it is for the evaluator, where that input is this: the moment, or
-- noon of the day by the clocks of the file's time zone.
clockAt :: ProveEnv -> Expr Resolved -> Maybe Time.UTCTime
clockAt penv = \case
  DateValue day -> (\tz -> TZ.localTimeToUTCTZ tz (Time.LocalTime day Time.midday)) <$> (clocksOf penv >>= tryLoadTZPure)
  x -> momentOf x

-- | A time of day by its seconds since midnight.
timeValue :: Rational -> Maybe (Expr Resolved)
timeValue s
  | s < 0 || s >= 86400 || denominator (s * 10 ^ (12 :: Int)) /= 1 = Nothing
  | otherwise = Just (App emptyAnno TC.timeFromHMSRef (map numeral [fromInteger (minutes `div` 60), fromInteger (minutes `mod` 60), s - 60 * fromInteger minutes]))
 where minutes = floor (s / 60) :: Integer

-- | A time of day by what the solver has for it. One before the day or after it is
-- written by its serial number, and a leap second within the day not at all.
timeOfClock :: Rational -> Maybe (Expr Resolved)
timeOfClock c
  | s < 60, m >= 0 = timeValue (m * 60 + s)
  | s < 60 || m == 24 * 60 - 1, denominator (s * 10 ^ (12 :: Int)) == 1 = Just (App emptyAnno (Def TC.timeFromSerialUnique TC.timeFromSerialName) [numeral ((m * 60 + s) / 86400)])
  | otherwise = Nothing
 where (m, s) = clockParts c

-- | ... and why it cannot be written, where it cannot.
unwritten :: Rational -> Text
unwritten c
  | s >= 60, m >= 0, m < 24 * 60 - 1 = "a leap second at the end of " <> two (minute `div` 60) <> ":" <> two (minute `mod` 60)
      <> ", which cannot be written; if ordinary times are meant, add that `TIME_SECOND` is `LESS THAN 60`"
  | otherwise = "a time of day that cannot be written"
 where
  (m, s) = clockParts c
  minute = floor m :: Integer
  two = Text.justifyRight 2 '0' . Text.pack . show

-- | A moment by its serial number, as the clocks of this time zone show it. Where
-- they show that time twice, the second is written in one that is always as far
-- from UTC, by whose clocks it is the same date and time.
momentValue :: Maybe Text -> Rational -> Maybe (Expr Resolved)
momentValue zone n = listToMaybe (mapMaybe written (fromMaybe "Etc/UTC" zone : fixed))
 where
  moment = timeOfSerial n
  showing name = (`TZ.utcToLocalTimeTZ` moment) <$> tryLoadTZPure name
  fixed = [ name | Just there <- [zone >>= showing], name <- "Etc/UTC" : [ "Etc/GMT" <> sign <> tshow h | sign <- ["+", "-"], h <- [1 .. 14 :: Int] ], showing name == Just there ]
  written name = do
    tz <- tryLoadTZPure name
    let there@(Time.LocalTime day time) = TZ.utcToLocalTimeTZ tz moment
    guard (TZ.localTimeToUTCTZ tz there == moment && denominator (n * 86400 * 10 ^ (12 :: Int)) == 1)
    t <- timeValue (toRational (Time.timeOfDayToTime time))
    pure (App emptyAnno TC.datetimeFromDTZRef [dateValue (serialOfDay day), t, text name])
  tshow = Text.pack . show

-- | ... and back.
momentOf :: Expr Resolved -> Maybe Time.UTCTime
momentOf = \case
  App _ f [DateValue day, App _ g [Lit _ (NumericLit _ h), Lit _ (NumericLit _ m), Lit _ (NumericLit _ s)], Lit _ (StringLit _ zone)]
    | getUnique f == getUnique TC.datetimeFromDTZRef, getUnique g == getUnique TC.timeFromHMSRef ->
        tryLoadTZPure zone <&> \tz -> TZ.localTimeToUTCTZ tz (Time.LocalTime day (Time.TimeOfDay (floor h) (floor m) (fromRational s)))
  _ -> Nothing

-- | A string by its place among those the rules write: one of them, or
-- another, a different one for each place and none that they write.
textValue :: [Text] -> Rational -> Expr Resolved
textValue written r
  | denominator r == 1, r > 0, t : _ <- drop (floor r - 1) written = text t
  | denominator r /= 1 = other (whole (numerator r) <> "/" <> whole (denominator r))
  | r <= 0 = other (whole (1 - numerator r))
  | otherwise = other ("no. " <> whole (numerator r))
 where
  other n = text (inventedText written <> n)
  whole = Text.pack . show

-- | How the strings begin that no rule writes: as none that they do.
inventedText :: [Text] -> Text
inventedText written = fromMaybe "" (find (\t -> not (any (t `Text.isPrefixOf`) written)) (iterate ("other " <>) "text "))

-- | A string by its place among those the rules write, where they put strings
-- in order: one that comes there among them, and before every one of a later
-- place. 'Left' where there is none, as before the empty string.
textAt :: [Text] -> Rational -> Either Text Text
textAt written place
  | denominator place == 1, place >= 1, t : _ <- drop (floor place - 1) written = Right t
  | place < 1 = between "" (listToMaybe written) (1 / (1 - place))
  | Just next <- listToMaybe (drop i written) = between before (Just next) (part / (1 - part))
  | otherwise = between before Nothing (place - toRational (length written))
 where
  i = floor place
  part = place - toRational i
  before = fromMaybe "" (listToMaybe (drop (min i (length written) - 1) written))
  between low high along = case lead low high of
    Just start | null (drop 200 (path along)) -> Right (low <> start <> Text.pack (path along))
    _ -> Left ("the solver takes a text that comes " <> (if Text.null low then "" else "after " <> showText low <> " and ") <> "before " <> maybe "every other" showText high <> ", and none is known")
  showText t = "\"" <> t <> "\""
  -- what follows a string so that what comes after that is before the next one
  lead low high = case high >>= Text.stripPrefix low of
    Nothing -> Just ""
    Just rest -> Text.uncons rest >>= \(c, _) -> Text.singleton <$> find (< c) ("aA0 " :: String)
  -- the way to a positive number down the tree of all of them, where what is
  -- on the left is smaller
  path x = case compare x 1 of
    LT -> 'a' : path (x / (1 - x))
    EQ -> "n"
    GT -> 'z' : path (x - 1)

-- | What stands for a value of a type that no value is known of.
noValue :: Text -> Expr Resolved
noValue t = Refuse emptyAnno (text (noValueOf <> t))

noValueOf :: Text
noValueOf = "no value tried of the type "

-- | Did the evaluator stop at such a value? It gives a REFUSE's own words.
readsNoValue :: Text -> Maybe Text
readsNoValue message = case Text.breakOn noValueOf message of
  (_, rest) | Text.null rest -> Nothing
            | otherwise -> Just (Text.takeWhile (`notElem` ("\"\n" :: String)) (Text.drop (Text.length noValueOf) rest))

-- | A value as a report shows it.
showValue :: Expr Resolved -> Text
showValue e = Text.unwords (Text.words (unquoted (prettyLayout (readable e))))
 where
  unquoted t = case Text.breakOn ("\"" <> asItIs) t of
    (before, rest)
      | Text.null rest -> t
      | (said, after') <- Text.breakOn "\"" (Text.drop (1 + Text.length asItIs) rest) -> before <> said <> unquoted (Text.drop 1 after')

-- | What a text that is shown without its quotes begins with.
asItIs :: Text
asItIs = "\xE000"

----------------------------------------------------------------------------
-- Sample values
----------------------------------------------------------------------------

-- | A value to be printed with 'L4.Print.prettyLayout'. A date is @29 February
-- 2024@. A number that has no short decimal form is a division, so that it is
-- exactly this value (@4 DIVIDED BY 3@, not @1.3333333333333333@); one with at
-- most six decimal places prints exactly as it is.
readable :: Expr Resolved -> Expr Resolved
readable = \case
  DateValue day -> shown (dayInWords day)
  App _ f [d, h, zone] | getUnique f == getUnique TC.datetimeFromDTZRef, DateValue day <- d, TimeValue t <- h, Lit _ (StringLit _ z) <- zone ->
    shown (dayInWords day <> " " <> t <> " " <> z)
  TimeValue t -> shown t
  Refuse _ (Lit _ (StringLit _ t)) | Just ty <- Text.stripPrefix noValueOf t -> shown ("(any " <> ty <> ")")
  Lit a (NumericLit b r)
    | not (shortDecimal r) ->
        DividedBy a (Lit a (NumericLit b (fromInteger (numerator r))))
                    (Lit a (NumericLit b (fromInteger (denominator r))))
  App a c args -> App a c (map readable args)
  List a [] -> App a TC.emptyRef []
  List a xs -> List a (map readable xs)
  Cons a x xs -> Cons a (readable x) (readable xs)
  e -> e
 where
  shown t = text (asItIs <> t)
  shortDecimal r = any (\k -> denominator (r * 10 ^ k) == 1) [0 .. 6 :: Int]

-- | 29 February 2024.
dayInWords :: Time.Day -> Text
dayInWords = Text.pack . Time.formatTime Time.defaultTimeLocale "%-d %B %-Y"

pattern DateValue :: Time.Day -> Expr Resolved
pattern DateValue day <- (dayOf -> Just day)

dayOf :: Expr Resolved -> Maybe Time.Day
dayOf = \case
  App _ f [Lit _ (NumericLit _ d), Lit _ (NumericLit _ m), Lit _ (NumericLit _ y)]
    | getUnique f == getUnique TC.dateFromDMYRef -> calendarDay (floor y) (floor m) (floor d)
  _ -> Nothing

-- | A time of day as it is written: 23:59:59.
pattern TimeValue :: Text -> Expr Resolved
pattern TimeValue t <- (timeInWords -> Just t)

timeInWords :: Expr Resolved -> Maybe Text
timeInWords = \case
  App _ f [Lit _ (NumericLit _ h), Lit _ (NumericLit _ m), Lit _ (NumericLit _ s)]
    | getUnique f == getUnique TC.timeFromHMSRef ->
        Just (Text.pack (Time.formatTime Time.defaultTimeLocale "%H:%M:%S%Q" (Time.TimeOfDay (floor h) (floor m) (fromRational s))))
  _ -> Nothing

-- | Every date in a value.
overDates :: Applicative f => (Time.Day -> f Time.Day) -> Expr Resolved -> f (Expr Resolved)
overDates f = \case
  DateValue day -> dateValue . serialOfDay <$> f day
  App a c args -> App a c <$> traverse (overDates f) args
  List a xs -> List a <$> traverse (overDates f) xs
  Cons a x xs -> Cons a <$> overDates f x <*> overDates f xs
  e -> pure e

-- | Whether every moment in a value is written by the clocks of this time zone.
inZone :: Maybe Text -> Expr Resolved -> Bool
inZone zone = \case
  App _ f [_, _, Lit _ (StringLit _ there)] | getUnique f == getUnique TC.datetimeFromDTZRef -> there == fromMaybe "Etc/UTC" zone
  App _ _ args -> all (inZone zone) args
  List _ xs -> all (inZone zone) xs
  Cons _ x xs -> inZone zone x && inZone zone xs
  _ -> True

datesIn :: Expr Resolved -> [Time.Day]
datesIn = getConst . overDates (Const . pure)

-- | The same values with all dates as many years earlier or later, so that the
-- last is near the present: with their leap years where they were, with their
-- days of the week too, and then with all that repeats in a calendar. A moment
-- that the clocks of the file's time zone show twice has no such year.
nearerYears :: Maybe Text -> [Expr Resolved] -> [[Expr Resolved]]
nearerYears zone vs = case [ y | all (inZone zone) vs, day <- concatMap datesIn vs, let (y, _, _) = Time.toGregorian day ] of
  years@(_ : _) | latest <- maximum years, latest < 2000 || latest > 2050 ->
    nubOrdOn fst [ (by, vs') | (from, period) <- [(2024, 4), (2010, 28), (2000, 400)], let by = from + (latest - from) `mod` period - latest
                 , Just vs' <- [traverse (overDates (later by)) vs] ] <&> snd
  _ -> []
 where
  later by day = let (y, m, d) = Time.toGregorian day in calendarDay (y + by) (toInteger m) (toInteger d)

-- | Each date, moment, time of day and number in a value, as the whole value with
-- that one so many steps later or more: days, seconds, or 1; and for a date or a
-- moment, its day and how many steps a day is. In the order of those the dates
-- come first, the latest before the others.
movable :: Maybe Text -> Expr Resolved -> [(Down (Maybe (Time.Day, Integer)), Integer -> Maybe (Expr Resolved))]
movable zone x = case x of
  DateValue day -> [(Down (Just (day, 1)), \n -> dateValue (serialOfDay day + n) <$ guard (abs n < 1000000))]
  App _ f [DateValue day, _, _] | getUnique f == getUnique TC.datetimeFromDTZRef, Just now <- momentOf x ->
    [(Down (Just (day, 86400)), \n -> momentValue zone (serialOfTime now + fromInteger n / 86400))]
  App _ f [Lit _ (NumericLit _ h), Lit _ (NumericLit _ m), Lit _ (NumericLit _ s)] | getUnique f == getUnique TC.timeFromHMSRef ->
    [(Down Nothing, \n -> timeValue (h * 3600 + m * 60 + s + fromInteger n))]
  Lit _ (NumericLit _ k) -> [(Down Nothing, Just . numeral . (k +) . fromInteger)]
  App a c args -> inside (App a c) args
  List a xs -> inside (List a) xs
  Cons a y ys -> inside (\case { [y', ys'] -> Cons a y' ys'; _ -> x }) [y, ys]
  _ -> []
 where
  inside build args =
    [ (when', fmap (\y -> build (take i args <> [y] <> drop (i + 1) args)) . by) | (i, arg) <- zip [0 ..] args, (when', by) <- movable zone arg ]

-- | Whether a value is easy to read, as 'inPlainValues' asks for.
isPlain :: Expr Resolved -> Bool
isPlain = \case
  DateValue day -> let (y, _, _) = Time.toGregorian day in y >= 1900 && y < 2100
  Lit _ (NumericLit _ n) -> n >= 0 && denominator n == 1
  -- a time that is not one of the day
  App _ f [_] | getUnique f == TC.timeFromSerialUnique -> False
  App _ _ args -> all isPlain args
  List _ xs -> all isPlain xs
  Cons _ x xs -> isPlain x && isPlain xs
  _ -> True

-- | A value a step simpler to read, in every way there is, the biggest step
-- first: a list without some of its items, and a number that is 0, positive,
-- whole or round.
simplerValues :: Expr Resolved -> [Expr Resolved]
simplerValues = \case
  Lit a (NumericLit b r) -> [ Lit a (NumericLit b x) | x <- simplerNumbers r ]
  -- a date is its day, month and year, which are not free to change
  App _ f _ | getUnique f == getUnique TC.dateFromDMYRef -> []
  App a c args -> App a c <$> oneSimpler args
  List a xs -> map (List a) (shorter xs <> oneSimpler xs)
  Cons a x xs -> xs : [ Cons a x' xs | x' <- simplerValues x ] <> [ Cons a x xs' | xs' <- simplerValues xs ]
  _ -> []
 where
  shorter xs = nubOrd
    [ take i xs <> drop (i + k) xs | k <- takeWhile (> 0) (iterate (`div` 2) (length xs)), i <- [0, k .. length xs - 1] ]
  oneSimpler = \case
    [] -> []
    x : xs -> [ x' : xs | x' <- simplerValues x ] <> [ x : xs' | xs' <- oneSimpler xs ]

-- | Numbers simpler to read than this one: each has fewer digits, or as many
-- and no sign.
simplerNumbers :: Rational -> [Rational]
simplerNumbers r = [ x | x <- nubOrd ([0, 1, signum r, negate r] <> rounded), effort x < effort r ]
 where
  rounded = [ fromInteger (f (r / unit) * numerator unit) | unit <- reverse (takeWhile (<= max 1 (abs r)) (iterate (* 10) 1)), f <- [truncate, awayFromZero] ]
  awayFromZero x = if x < 0 then floor x else ceiling x :: Integer
  effort :: Rational -> (Int, Bool, Integer)
  effort x = (digits (numerator x) + (if denominator x == 1 then 0 else 1 + digits (denominator x)), x < 0, abs (numerator x))
  digits n = length (dropWhileEnd (== '0') (show (abs n)))

-- | The most parts a sample value may have.
maxSampleNodes :: Int
maxSampleNodes = 500000

-- | One value of a sort for @l4 prove@'s check of a proof, with what the check
-- needs to know of it without looking inside: its size in parts, and the
-- constructors it is built with, as numbers ('constructorNumbers'), both worked
-- out as it is built, from those of its fields, so a value of a million parts
-- costs nothing to measure.
-- The expression itself is not looked at until the evaluator is asked.
-- (The constructors are numbers and not 'Unique's because a set of the latter,
-- made at every part of a value of two hundred thousand, cost six seconds: a
-- comparison of two names is not cheap.)
data SampleValue = SampleValue
  { svSize  :: !Int
  , svCtors :: !IntSet.IntSet
  , svExpr  :: Expr Resolved
  }

-- | A number for each constructor of each datatype of the obligation, which is
-- how 'svCtors' names them.
constructorNumbers :: Obligation -> Map Unique Int
constructorNumbers ob =
  Map.fromList (zip (nubOrd [ getUnique cd.cdResolved | cds <- Map.elems ob.obDatatypes, cd <- cds ]) [0 ..])

-- | A small, deterministic set of values of a sort, for @l4 prove@'s check of
-- an @unsat@ answer: the evaluator is asked at these values, and must say
-- TRUE at each.
-- Both Booleans; for a number, 'numberOrder' of the numbers the rule writes;
-- for a datatype, the values of its constructors taken in turn ('roundRobin'),
-- so that every constructor has had one before any has a second, each the
-- constructor over its fields' values, combined as 'combineRows' combines the
-- inputs of an assertion (to depth 2, at most 256 of them; below that, see
-- 'samplesOver').
-- The guarantees of the combination, and what is not guaranteed, are written
-- at "L4.Prove.Sample", whose order of values and combination these are; a
-- deep value comes in the three variants described below.
proofSamples :: Obligation -> Sort -> [SampleValue]
proofSamples ob = samplesOver ob ob.obUnread (numberOrder ob.obLiterals)

proofSampleValues :: Obligation -> Sort -> [Expr Resolved]
proofSampleValues ob = map (.svExpr) . proofSamples ob

-- | The values @l4 coverage@ tries an input at before it asks a solver: both
-- Booleans; for a number, 0 and each number the rule writes, with one either
-- side of it; for a datatype, its constructors over their fields' values, as
-- for a proof's check. Whole numbers only: a rule's thresholds are usually
-- whole, and an input that reaches a combination is found the faster.
sampleValues :: Obligation -> Sort -> [Expr Resolved]
sampleValues ob = map (.svExpr) . samplesOver ob Set.empty (nubOrd (0 : concat [ [r, r - 1, r + 1] | r <- ob.obLiterals ]))

-- | The dates tried: each the rule writes, with the days either side of it,
-- then a few whose place in the month or the year is an edge, such as those
-- that a month or a year later is a day there is not, and last those where a
-- rule of dates most often goes wrong: 1900, which has no 29 February, year 0,
-- which has one, and a year before it. After those come the edges that
-- "L4.Prove.Sample" lists ('dateOrder' of no written date): leap and common
-- ends of February, ends of years, 1900 and 2000, and year 0 and the years
-- before it, -4 among them.
sampleDates :: Obligation -> [Integer]
sampleDates ob = nubOrd (concat [ [n, n - 1, n + 1] | n <- ob.obDates ] <> map serial ([(2025, 1, 15), (2024, 2, 29), (2025, 1, 31), (2025, 12, 31), (2000, 1, 1), (1900, 2, 28), (0, 2, 29), (-1, 12, 31)] <> [ (y, m, d) | (d, m, y) <- dateOrder [] ]))
 where
  serial (y, m, d) = serialOfDay (Time.fromGregorian y (fromInteger m) (fromInteger d))

-- | The strings tried: one the rules do not write, then each they do, and
-- where they put strings in order, one on either side of each.
sampleTexts :: Obligation -> [Text]
sampleTexts ob = nubOrd ((inventedText ob.obTexts <> "1") : ob.obTexts <> [ t | ob.obTextOrder, i <- [0 .. length ob.obTexts], Right t <- [textAt ob.obTexts (toRational i + 1 / 2)] ])

-- | The constructors a sort reaches that no sample value can use, because
-- every value built with one has more than 'maxSampleNodes' parts. Only the
-- outermost are named: a constructor that can be built only inside one of
-- these is not listed again. A proof over such a sort was checked without
-- them, and the report says so.
tooLargeConstructors :: Obligation -> Sort -> [Resolved]
tooLargeConstructors ob srt = nubOrdOn getUnique [ cd.cdResolved | (True, cd) <- reachedConstructors ob srt ]

-- | Every constructor a sort reaches, through its fields, that is not too large
-- for a sample value ('tooLargeConstructors' names those, and what can be built
-- only inside them is not reached here either). The report names those of
-- them that no point of a check that stopped early used.
usableConstructors :: Obligation -> Sort -> [Resolved]
usableConstructors ob srt = nubOrdOn getUnique [ cd.cdResolved | (False, cd) <- reachedConstructors ob srt ]

-- | The constructors a sort reaches, depth first, each type visited once (a
-- record whose two fields have one type is not walked twice, which for a record
-- eighteen levels deep is 262,144 times, and took seconds), each with whether
-- every value built with it is too large. A constructor that is too large is
-- listed and not entered.
reachedConstructors :: Obligation -> Sort -> [(Bool, CtorDef)]
reachedConstructors ob = reverse . snd . go (Set.empty, [])
 where
  go acc@(seen, out) = \case
    s@(SData _ _)
      | Set.member s seen -> acc
      | otherwise -> foldl' step (Set.insert s seen, out) (ctors s)
    _ -> acc
  step (seen, out) cd
    | everyValueTooLarge cd = (seen, (True, cd) : out)
    | otherwise = foldl' go (seen, (False, cd) : out) cd.cdFields
  everyValueTooLarge cd = ctorSize sizes cd > maxSampleNodes
  ctors u = Map.findWithDefault [] u ob.obDatatypes
  -- the fewest parts of any value of each type, found by relaxing from
  -- "more than the limit" (which also stands for a type with no value, and
  -- the lowering has refused those before a sample is asked for)
  sizes = iterate relax (Map.map (const (maxSampleNodes + 1)) ob.obDatatypes) !! (Map.size ob.obDatatypes + 1)
  relax m = Map.mapWithKey (\u _ -> minimum (maxSampleNodes + 1 : map (ctorSize m) (ctors u))) m
  ctorSize m c = min (maxSampleNodes + 1) (1 + sum [ sizeOf m f | f <- c.cdFields ])
  sizeOf m = \case
    s@(SData _ _) -> Map.findWithDefault (maxSampleNodes + 1) s m
    _ -> 1

-- | The values of a sort, given the fields to try at one value only.
samplesOver :: Obligation -> Set Unique -> [Rational] -> Sort -> [SampleValue]
samplesOver ob once numbers = toList . goS (2 :: Int)
 where
  -- Each value comes with its size, in parts, and one of more than
  -- 'maxSampleNodes' is left out: a record of twenty levels with two fields at
  -- each has a smallest value of 1,572,863 parts, which the evaluator took four
  -- seconds and a gigabyte and a half to compare with itself (measured before
  -- the limit existed). A type left with no value at all makes the proof
  -- unknown (see "L4.Cli.Prove"), never proved.
  --
  -- The values of a sort come as a sequence, made once for each sort and depth
  -- however many records hold it: the inner choice of a choice of choices is the
  -- same for every option of the outer one, and a list of it made again for each
  -- of them took time and memory in proportion to the square of the options.
  goS :: Int -> Sort -> Seq.Seq SampleValue
  goS depth = \case
    SBool -> boolValues
    SReal -> numberValues
    SDate -> dateValues
    SText -> textValues
    SOther t -> Seq.fromList (map one (otherValues t))
    s@(SData _ _) -> memoS MapLazy.! (max 0 (min 2 depth), s)
  boolValues = Seq.fromList [leaf TC.trueRef, leaf TC.falseRef]
  numberValues = Seq.fromList (map (one . numeral) numbers)
  dateValues = Seq.fromList (map (one . dateValue) dates)
  textValues = Seq.fromList (map (one . text) texts)
  dates = sampleDates ob
  texts = sampleTexts ob
  -- midnight, noon, and the last second of a day
  otherValues = \case
    "TIME" -> mapMaybe timeValue secondsTried
    "DATETIME" -> catMaybes [ momentValue ob.obZone (fromInteger d + s / 86400) | (d, s) <- zip dates (cycle secondsTried) ]
    t -> [noValue t]
  secondsTried = [0, 43200, 86399]
  one = SampleValue 1 IntSet.empty
  -- lazy: a value is made only when something asks for its sort. Every sort
  -- 'goS' is asked for is a key: a datatype is registered in 'obDatatypes' before
  -- its fields are sorted, and what 'sortOf' returns for one is that registered
  -- type (a synonym is already the sort of what it names).
  memoS = MapLazy.fromList [ ((d, u), build d u) | d <- [0 .. 2], u <- Map.keys ob.obDatatypes ]
  build depth u
    | depth <= 0 = Seq.fromList (concat [ smallestOf j u | j <- [0 .. 2] ])
    -- The constructors take turns, so that every one has had a value before
    -- any has a second: a check that keeps the first few values of a list
    -- (the 64 points) still reaches every option of a choice, and so does a
    -- budget that leaves out only what is too large to try ('withinBudget').
    | otherwise =
        Seq.fromList $ roundRobin
          [ [ v | v <- map (ctorValue no cd) (combineSeqs 256 (zipWith (fieldValues (depth - 1)) cd.cdNames cd.cdFields))
                , v.svSize <= maxSampleNodes ]
          | (no, cd) <- numberedCtors u ]
  fieldValues depth name srt = case name of
    Just f | Set.member (getUnique f) once -> Seq.take 1 (goS depth srt)
    _ -> goS depth srt
  leaf ref = one (App emptyAnno ref [])
  ctorValue no cd fs =
    SampleValue
      (1 + sum (map (.svSize) fs))
      (IntSet.insert no (IntSet.unions (map (.svCtors) fs)))
      (buildValue cd.cdResolved (map (.svExpr) fs))
  -- Below the depth that gets every combination, a few values per
  -- constructor: each field is the smallest value of its own type (a type with
  -- no value of its own, such as a record that contains itself, leaves its
  -- constructor out).
  -- Without these, a record nested three deep had no sample values at all,
  -- and neither had anything that contained it.
  -- The smallest value comes in up to three variants, the j-th of which puts
  -- the j-th number of the list in every number, and a truth value that
  -- alternates, so that a number held three records deep is checked at three
  -- values and not one: three for a constructor that reaches a number, two for
  -- one that reaches only a truth value, one for one that reaches neither.
  smallestOf j u = [ v | (cd, v) <- smallestCtors j Set.empty u, j < variants cd ]
  variants cd
    | any (reaches (`elem` [SReal, SDate, SText])) cd.cdFields = 3 :: Int
    | any (reaches (== SBool)) cd.cdFields = 2
    | otherwise = 1
  -- does the sort reach a sort of this kind, through fields? Each type is
  -- visited once: a record whose two fields have one type is not walked twice.
  reaches :: (Sort -> Bool) -> Sort -> Bool
  reaches p = fst . walk Set.empty
   where
    walk seen = \case
      s@(SData _ _)
        | Set.member s seen -> (False, seen)
        | otherwise ->
            foldl' (\(found, sn) f -> if found then (True, sn) else walk sn f)
                   (False, Set.insert s seen) (concatMap (.cdFields) (ctors s))
      srt -> (p srt, seen)
  smallest j seen = \case
    SBool -> [leaf (if even j then TC.trueRef else TC.falseRef)]
    SReal -> map (one . numeral) (take 1 (drop j numbers))
    SDate -> map (one . dateValue) (take 1 (drop j dates))
    SText -> map (one . text) (take 1 (drop j texts))
    SOther t -> take 1 (map one (drop (j `mod` length (otherValues t)) (otherValues t)))
    s@(SData _ _)
      | Set.member s seen -> []
      | otherwise -> map snd (smallestCtors j seen s)
  smallestCtors j seen u =
    [ (cd, v)
    | (no, cd) <- numberedCtors u
    , let fields = perField (smallest j (Set.insert u seen)) cd.cdFields
    , all (not . null) fields
    , let v = ctorValue no cd [ minimumBy (comparing (.svSize)) f | f <- fields ]
    , v.svSize <= maxSampleNodes ]
  -- The values of each distinct sort among a record's fields are made once, so
  -- that a record whose two fields have one type holds one value in both, and a
  -- record eighteen levels deep, two fields at each, is eighteen values and not
  -- a quarter of a million: a value is its size and its constructors, worked
  -- out as it is built, and the evaluator is the only one to walk it in full.
  -- Without this, every candidate point of a type of forty large options was
  -- built part by part, and held, before the budget chose three.
  -- (The sorts are made distinct before their values are: a thunk for each field
  -- would be made twice, and the walk doubled at every level. And the table is
  -- lazy: a strict one makes the values of every field before the first is
  -- looked at, which defeats the stop at the first field that has none, and a
  -- type built from two others, each from two more, is built as often as its
  -- parts, though everything above a size is left out as soon as the first of
  -- its fields is.)
  perField :: (Sort -> [a]) -> [Sort] -> [[a]]
  perField f srts = map (table MapLazy.!) srts
   where table = MapLazy.fromList [ (srt, f srt) | srt <- nubOrd srts ]
  ctors u = map snd (numberedCtors u)
  numberedCtors u = Map.findWithDefault [] u numbered
  -- each constructor with its number, found once for the whole obligation
  numbered = Map.map (\cds -> [ (numberOf cd, cd) | cd <- cds ]) ob.obDatatypes
  numberOf cd = Map.findWithDefault 0 (getUnique cd.cdResolved) numberMap
  numberMap = constructorNumbers ob
