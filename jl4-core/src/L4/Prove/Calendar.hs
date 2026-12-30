-- | Dates, for a solver.
--
-- A date is the whole number @DATE_SERIAL@ gives it, so counting days and
-- comparing dates is arithmetic. Its day, month and year are three more whole
-- numbers, held to being the parts of that day. Relating the two is what costs a
-- solver time: it divides by 4, 100 and 400. Three things spare it most of that.
--
-- * The parts of a date a few days from one whose parts are known follow from
--   those: at most one month ends in between ('nearby'). So do those of a day of
--   a month, counted from its first.
-- * Of two dates whose parts are known, the earlier is the one with the
--   earlier year, or month, or day ('orderOfDates').
-- * The calendar repeats every 400 years, to the weekday. A question that stays
--   the same when every date moves by 400 years has an answer in any 400 years,
--   if it has one ('oneCycle').
module L4.Prove.Calendar
  ( serialOfDay
  , dayOfSerial
  , serialOfTime
  , timeOfSerial
  , Parts
  , calendar
  , calendarDay
  , calendarLeap
  , monthLength
  , lengthRange
  , isDay
  , sameDay
  , nearby
  , Dated (..)
  , orderOfDates
  , oneCycle
  , zoneFunctions
  ) where

import Base
import Data.Ratio (denominator, numerator)
import qualified Data.Map.Strict as Map
import qualified Data.Text as Text
import qualified Data.Time as Time
import qualified Data.Time.Zones as TZ
import qualified Data.Time.Zones.Types as TZ
import qualified Data.Vector.Unboxed as Vector

import L4.Prove.Fold
import L4.Prove.Smt

-- | L4 numbers the days from 1 January of the year 0, which is -1.
serialOfDay :: Time.Day -> Integer
serialOfDay d = Time.diffDays d (Time.fromGregorian 0 1 1) - 1

dayOfSerial :: Integer -> Time.Day
dayOfSerial n = Time.addDays (n + 1) (Time.fromGregorian 0 1 1)

-- | A moment as L4 numbers it: the day by UTC, and how much of it is over.
serialOfTime :: Time.UTCTime -> Rational
serialOfTime t = fromInteger (serialOfDay (Time.utctDay t)) + toRational (Time.utctDayTime t) / 86400

timeOfSerial :: Rational -> Time.UTCTime
timeOfSerial n = Time.UTCTime (dayOfSerial day) (fromRational ((n - fromInteger day) * 86400))
 where day = floor n

-- | The day, month and year of a date.
type Parts = (SExpr, SExpr, SExpr)

calendarDay, calendarValid, calendarLeap, calendarLength :: Text
calendarDay = "|l4.calendar.day|"
calendarValid = "|l4.calendar.valid|"
calendarLeap = "|l4.calendar.leap|"
calendarLength = "|l4.calendar.length|"

-- | The functions of the script: whether a year is a leap year, how many days a
-- month has, whether there is such a day, and its serial number. The first two
-- are written as `is leap year` and `Days in month` of the library daydate come
-- out: to the solver, the two are then one term, where it takes ten seconds to
-- find that they are equal.
calendar :: [(Text, SExpr)]
calendar =
  [ function calendarLeap ["y"] "Bool"
      "(or (and (= (mod y 4) 0) (not (= (mod y 100) 0))) (= (mod y 400) 0))"
  , function calendarLength ["m", "y"] "Int"
      ("(ite (or (= m 4) (or (= m 6) (or (= m 9) (= m 11)))) 30 (ite (= m 2) (ite (" <> calendarLeap <> " y) 29 28) 31))")
  , function calendarValid ["d", "m", "y"] "Bool"
      ("(and (<= 1 m 12) (<= 1 d (" <> calendarLength <> " m y)))")
  , function calendarDay ["d", "m", "y"] "Int"
      ("(+ (* 365 (- y 1)) (div (- y 1) 4) (- (div (- y 1) 100)) (div (- y 1) 400) "
       <> "(ite (<= m 2) (* 31 (- m 1)) (+ 59 (ite (" <> calendarLeap <> " y) 1 0) (div (+ (* 153 (- m 3)) 2) 5))) d 364)")
  ]
 where
  function name ps ty body = (name,) $
    SList ([Atom "define-fun", Atom name, SList [ SList [Atom p, Atom "Int"] | p <- ps ], Atom ty]
             <> either (const []) (take 1) (parseSExprs body))

-- | How many days a month of a year has.
monthLength :: SExpr -> SExpr -> SExpr
monthLength m y = case numerator <$> readRational m of
  Just k | k `elem` [4, 6, 9, 11] -> intLit 30
         | k /= 2 -> intLit 31
  _ -> SList [Atom calendarLength, m, y]

-- | ... which is between these.
lengthRange :: SExpr -> Maybe Range
lengthRange = \case
  SList [Atom f, _, _] | f == calendarLength -> Just (28, 31)
  _ -> Nothing

-- | Whether there is such a day, as conditions that all have to hold.
isDay :: Parts -> [SExpr]
isDay (d, m, y) = [sCompare ">=" m (intLit 1), sCompare "<=" m (intLit 12), sCompare ">=" d (intLit 1), sCompare "<=" d (monthLength m y)]

-- | That these are the parts of the day.
sameDay :: SExpr -> Parts -> SExpr
sameDay n (d, m, y) = SList [Atom "and", SList [Atom calendarValid, d, m, y], SList [Atom "=", n, SList [Atom calendarDay, d, m, y]]]

----------------------------------------------------------------------------
-- Nearby
----------------------------------------------------------------------------

-- | The parts of the date so many days after one, or so many before it, where
-- that is few enough for at most one month to end in between. It is given how to
-- name a term that is used more than once, and what the range of a term is.
nearby :: Monad m => (Text -> Text -> SExpr -> m SExpr) -> (SExpr -> Maybe Range) -> SExpr -> Parts -> Maybe (m Parts)
nearby name range k (d, m, y) = case (range k, range (intPlus d k)) of
  (Just (0, 0), _) -> Just (pure (d, m, y))
  (Just (l, h), _) | l >= 0, h <= shortest -> Just onward
                   | h <= 0, l >= negate shortest -> Just back
  (_, Just (l, h)) | l >= 1, h <= 2 * shortest -> Just onward
  _ -> Nothing
 where
  shortest = 28
  onward = do
    len <- name "days in month" "Int" (monthLength m y)
    moved <- name "day" "Int" (intPlus d k)
    within <- name "same month" "Bool" (sCompare "<=" moved len)
    let december = sEq m (intLit 12)
    finished within moved (SList [Atom "-", moved, len]) (sIte december (intLit 1) (intOffset m 1)) (sIte december (intOffset y 1) y)
  back = do
    let january = sEq m (intLit 1)
    before <- name "month" "Int" (sIte january (intLit 12) (intOffset m (-1)))
    year <- name "year" "Int" (sIte january (intOffset y (-1)) y)
    len <- name "days in month" "Int" (monthLength before year)
    moved <- name "day" "Int" (intPlus d k)
    within <- name "same month" "Bool" (sCompare ">=" moved (intLit 1))
    finished within moved (SList [Atom "+", moved, len]) before year
  finished within moved rest month year =
    (,,) <$> name "day" "Int" (sIte within moved rest) <*> name "month" "Int" (sIte within m month) <*> name "year" "Int" (sIte within y year)

----------------------------------------------------------------------------
-- Order
----------------------------------------------------------------------------

-- | A date whose parts are known, and whether they are those of a day that
-- there is, where that is not certain.
data Dated = Dated
  { daSerial :: !SExpr
  , daParts  :: !Parts
  , daIsDay  :: !(Maybe SExpr)
  }

-- | That each two of these dates are in the order of their parts. It follows
-- from what the script says of them, and a solver takes long to find it.
orderOfDates :: [Dated] -> [SExpr]
orderOfDates ds = [ SList [Atom "assert", sImplies (sAnd (catMaybes [a.daIsDay, b.daIsDay])) (order a b)] | a : later <- tails ds, b <- later ]
 where
  order a b =
    let (d, m, y) = a.daParts
        (d', m', y') = b.daParts
        less x x' = SList [Atom "<", x, x']
        same x x' = SList [Atom "=", x, x']
    in SList
         [ Atom "and"
         , same (less a.daSerial b.daSerial) (sOr [less y y', sAnd [same y y', sOr [less m m', sAnd [same m m', less d d']]]])
         , same (same a.daSerial b.daSerial) (sAnd [same d d', same m m', same y y']) ]

----------------------------------------------------------------------------
-- The cycle of 400 years
----------------------------------------------------------------------------

-- | For a script whose commands stay as true as they are when every date moves
-- by 400 years: that the first year it reads is one of 2000 to 2399. It has a
-- solution with that where it has one without. 'Nothing' for a script that reads
-- no year, or that would change, because it names a date or a year, say.
--
-- This is a check of units. Each number of the script has a weight, how far it
-- moves: a year by 400 and a day's serial number by the 146097 days of 400
-- years. Both sides of a comparison must weigh the same, and what is divided by
-- 7 must weigh a multiple of 7. What the constants and the fields weigh is
-- solved for: each comparison is an equation between them.
--
-- Only one year is held to: two dates may be further apart than that.
oneCycle :: [SExpr] -> Maybe SExpr
oneCycle script = do
  (year, (moving, by)) <- listToMaybe [ (y, m) | (y, w) <- reverse end.years, Just m <- [Map.lookupMin (resolve end w)] ]
  -- what depends on this one constant moves, and nothing else
  let moved w = maybe 0 (* (400 / by)) (Map.lookup moving (resolve end w))
  guard (all (\(w, k) -> denominator (moved w / k) == 1) end.multiples)
  pure (SList [Atom "assert", SList [Atom "<=", intLit 2000, year, intLit 2399]])
 where
  end = execState (traverse_ command script) (Weights Map.empty Map.empty Map.empty [] [])

-- | How far a number moves, as so many times the movement of these symbols.
type Weight = Map Text Rational

data Weights = Weights
  { solved    :: !(Map Text Weight)       -- ^ a constant or a field, by others
  , defined   :: !(Map Text Weight)       -- ^ what a definition weighs
  , fields    :: !(Map Text [Text])       -- ^ the fields of a constructor, and of a field none
  , multiples :: ![(Weight, Rational)]    -- ^ what must weigh a multiple of this
  , years     :: ![(SExpr, Weight)]       -- ^ every year, newest first
  }

-- | A weight without the symbols that are solved for.
resolve :: Weights -> Weight -> Weight
resolve st w = Map.foldlWithKey' (\acc s q -> add acc (scale q (maybe (Map.singleton s 1) (resolve st) (Map.lookup s st.solved)))) Map.empty w

add :: Weight -> Weight -> Weight
add = Map.mergeWithKey (\_ a b -> if a + b == 0 then Nothing else Just (a + b)) id id

scale :: Rational -> Weight -> Weight
scale q | q == 0 = const Map.empty
        | otherwise = Map.map (* q)

command :: SExpr -> State Weights ()
command = \case
  SList [Atom "declare-const", Atom name, Atom "Int"] -> multiple (Map.singleton name 1) 1
  SList [Atom "define-fun", Atom name, SList [], _, body] -> do
    w <- weigh body
    modify' \st -> st { defined = Map.insert name w st.defined }
  SList [Atom "declare-datatypes", _, SList types] ->
    for_ [ (c, [ (f, ty) | SList [Atom f, Atom ty] <- fs ]) | SList cs <- types, SList (Atom c : fs) <- cs ] \(c, fs) -> do
      modify' \st -> st { fields = Map.insert c (map fst fs) (foldr ((`Map.insert` []) . fst) st.fields fs) }
      sequence_ [ multiple (Map.singleton f 1) 1 | (f, "Int") <- fs ]
  SList [Atom "assert", x] -> void (weigh x)
  _ -> pure ()

multiple :: Weight -> Rational -> State Weights ()
multiple w k = unless (Map.null w) $ modify' \st -> st { multiples = (w, k) : st.multiples }

-- | That two weights are the same.
equal :: Weight -> Weight -> State Weights ()
equal a b = do
  w <- gets (`resolve` add a (scale (-1) b))
  for_ (Map.lookupMin w) \(s, q) -> modify' \st -> st { solved = Map.insert s (scale (-1 / q) (Map.delete s w)) st.solved }

-- | What a term weighs. A condition and a value built by a constructor have no
-- weight of their own: that they are given one here constrains nothing.
weigh :: SExpr -> State Weights Weight
weigh = \case
  x | isConstant x -> pure Map.empty
  Atom s | "|" `Text.isPrefixOf` s -> gets (fromMaybe (Map.singleton s 1) . Map.lookup s . (.defined))
         | otherwise -> pure Map.empty
  SList [Atom "to_real", x] -> weigh x
  SList [Atom "to_int", x] -> weigh x >>= \w -> w <$ multiple w 1
  SList [Atom "is_int", x] -> weigh x >>= \w -> Map.empty <$ multiple w 1
  SList (Atom "+" : xs) -> foldl' add Map.empty <$> traverse weigh xs
  SList [Atom "-", x] -> scale (-1) <$> weigh x
  SList (Atom "-" : x : xs) -> (\w ws -> foldl' add w (map (scale (-1)) ws)) <$> weigh x <*> traverse weigh xs
  SList [Atom "*", a, b]
    | Just k <- readRational a -> scale k <$> weigh b
    | Just k <- readRational b -> scale k <$> weigh a
  SList [Atom "/", a, b] | Just k <- readRational b, k /= 0 -> scale (1 / k) <$> weigh a
  SList [Atom op, a, b]
    | op == "div" || op == "mod", Just k <- readRational b, k /= 0 -> do
        w <- weigh a
        multiple w k
        pure (if op == "div" then scale (1 / k) w else Map.empty)
  SList [Atom "ite", c, a, b] -> do
    void (weigh c)
    w <- weigh a
    w <$ (equal w =<< weigh b)
  SList (Atom op : x : xs) | op `elem` ["=", "<", "<=", ">", ">="] -> do
    w <- weigh x
    Map.empty <$ for_ xs (equal w <=< weigh)
  SList [Atom f, y] | f == calendarLeap -> Map.empty <$ yearOf y
  SList [Atom f, m, y] | f == calendarLength -> still m *> (Map.empty <$ yearOf y)
  SList [Atom f, d, m, y]
    | f == calendarValid -> still d *> still m *> (Map.empty <$ yearOf y)
    | f == calendarDay -> do
        still m
        w <- yearOf y
        add (scale (146097 / 400) w) <$> weigh d
  SList (f : xs) -> gets (\st -> case f of { Atom name -> Map.lookup name st.fields; _ -> Nothing }) >>= \case
    -- a field weighs the same in every value
    Just [] | Atom name <- f -> Map.singleton name 1 <$ traverse_ weigh xs
    Just own -> Map.empty <$ zipWithM_ (\name -> equal (Map.singleton name 1) <=< weigh) own xs
    -- AND, OR, a product of two terms, or what is not known here
    Nothing -> Map.empty <$ traverse_ still xs
  SList [] -> pure Map.empty
 where
  still x = weigh x >>= equal Map.empty
  yearOf y = do
    w <- weigh y
    multiple w 400
    modify' \st -> st { years = (y, w) : st.years }
    pure w

----------------------------------------------------------------------------
-- Time zones
----------------------------------------------------------------------------

-- | How far the clocks of a time zone are ahead of UTC, in days, as two functions
-- of the script: of a moment, and of what those clocks show. They are the tables
-- that the evaluator reads, so where clocks go back an hour, and one time is
-- shown twice, or on an hour, and one is not shown, the two are right as well.
zoneFunctions :: Text -> TZ.TZ -> (Text, SExpr, Text, SExpr)
zoneFunctions zone tz = (ofMoment, function ofMoment (steps changes ahead), ofClock, function ofClock (steps shownThen aheadShown))
 where
  ofMoment = "|l4.zone." <> escapeName zone <> "|"
  ofClock = "|l4.zone." <> escapeName zone <> ".shown|"
  function name body = SList [Atom "define-fun", Atom name, SList [SList [Atom "t", Atom "Real"]], Atom "Real", body]
  -- in seconds from 1970; the first is the beginning of time
  changes = map toInteger (drop 1 (Vector.toList (TZ._tzTrans tz)))
  offsets = map toInteger (Vector.toList (TZ._tzDiffs tz))
  shownThen = nubOrd (sort (concat (zipWith3 (\t before after -> [t + before, t + after]) changes offsets (drop 1 offsets))))
  epoch = serialOfDay (Time.fromGregorian 1970 1 1)
  at s = timeOfSerial (fromInteger epoch + fromInteger s / 86400)
  asShown (Time.UTCTime day time) = Time.LocalTime day (Time.timeToTimeOfDay time)
  between a b = round (Time.diffUTCTime a b) :: Integer
  ahead s = between (Time.localTimeToUTC Time.utc (TZ.utcToLocalTimeTZ tz (at s))) (at s)
  aheadShown s = between (at s) (TZ.localTimeToUTCTZ tz (asShown (at s)))
  -- one value from each of these seconds on, looked up by halves
  steps from value = halves (joined [ (s, value s) | s <- maybe 0 (subtract 1) (listToMaybe from) : from ])
  joined ((s, a) : (_, b) : more) | a == b = joined ((s, a) : more)
  joined (x : more) = x : joined more
  joined [] = []
  halves = \case
    [] -> realLit 0
    [(_, a)] -> realLit (fromInteger a / 86400)
    xs -> let (early, late) = splitAt (length xs `div` 2) xs
              start = maybe 0 fst (listToMaybe late)
           in SList [Atom "ite", SList [Atom "<", Atom "t", realLit (fromInteger epoch + fromInteger start / 86400)], halves early, halves late]
