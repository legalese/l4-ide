{-# LANGUAGE OverloadedStrings #-}
-- | The calendar that @l4 prove@ and @l4 coverage@ give a solver, against the
-- one of the @time@ library, which is what the evaluator counts with. A mistake
-- in it would prove what is false. These tests need no solver: they work out
-- the terms that a solver is given.
module ProveCalendarSpec (spec) where

import Control.Monad (forM_)
import Data.Functor.Identity (runIdentity)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as Map
import Data.Maybe (isJust, isNothing)
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Time as Time
import qualified Data.Time.Zones as TZ
import Test.Hspec

import L4.Print (tryLoadTZPure)
import L4.Prove.Calendar
import L4.Prove.Smt

-- | What a term over whole numbers comes to. TRUE is 1.
value :: Map Text Integer -> SExpr -> Integer
value env = \case
  Atom a | Just v <- Map.lookup a env -> v
         | a == "true" -> 1
         | a == "false" -> 0
         | otherwise -> read (Text.unpack a)
  SList [Atom "ite", c, a, b] -> if value env c == 1 then value env a else value env b
  SList [Atom "-", a] -> negate (value env a)
  SList (Atom f : args) | Just (params, body) <- Map.lookup f functions -> value (Map.fromList (zip params (map (value env) args))) body
                        | otherwise -> operator f (map (value env) args)
  e -> error (show e)
 where
  operator f xs = case f of
    "+" -> sum xs
    "-" -> foldl1 (-) xs
    "*" -> product xs
    "div" -> foldl1 div xs
    "mod" -> foldl1 mod xs
    "and" -> minimum (1 : xs)
    "or" -> maximum (0 : xs)
    "not" -> 1 - sum xs
    "=>" -> maximum (last xs : map (1 -) (init xs))
    "=" -> chain (==) xs
    "<" -> chain (<) xs
    "<=" -> chain (<=) xs
    ">" -> chain (>) xs
    ">=" -> chain (>=) xs
    _ -> error (Text.unpack f)
  chain op xs = if and (zipWith op xs (drop 1 xs)) then 1 else 0
  functions = Map.fromList
    [ (name, ([ p | SList [Atom p, _] <- params ], body)) | (name, SList [_, _, SList params, _, body]) <- calendar ]

-- | What a function of the script that only compares comes to.
applied :: SExpr -> Rational -> Rational
applied f x = case f of
  SList [_, _, _, _, body] -> go body
  _ -> error (show f)
 where
  go = \case
    SList [Atom "ite", SList [Atom "<", _, limit], a, b] -> go (if x < literal limit then a else b)
    e -> literal e
  literal e = maybe (error (show e)) id (readRational e)

every :: Int -> [a] -> [a]
every n = \case
  [] -> []
  x : xs -> x : every n (drop (n - 1) xs)

number :: Integer -> SExpr
number = Atom . Text.pack . show

partsOf :: Time.Day -> (Integer, Integer, Integer)
partsOf day = let (y, m, d) = Time.toGregorian day in (toInteger d, toInteger m, y)

termsOf :: Time.Day -> Parts
termsOf day = let (d, m, y) = partsOf day in (number d, number m, number y)

-- | Every day of nine years with a turn of the century that is a leap year and
-- one that is not, the days around the year 0, and one in 97 of two thousand
-- years.
days :: [Time.Day]
days = concat [ [Time.fromGregorian a 1 1 .. Time.fromGregorian b 12 31] | (a, b) <- [(1896, 1904), (1999, 2001), (-1, 1)] ]
  <> takeWhile (< Time.fromGregorian 2500 1 1) (iterate (Time.addDays 97) (Time.fromGregorian (-500) 1 1))

spec :: Spec
spec = describe "L4.Prove.Calendar" do
  it "numbers the days as DATE_SERIAL does, and reads a number back as its day" do
    [ day | day <- days, value Map.empty (sameDay (number (serialOfDay day)) (termsOf day)) /= 1 ] `shouldBe` []
    [ day | day <- days, value Map.empty (sameDay (number (serialOfDay day + 1)) (termsOf day)) /= 0 ] `shouldBe` []
    [ day | day <- days, dayOfSerial (serialOfDay day) /= day ] `shouldBe` []

  it "knows which days there are" do
    let there d m y = minimum (map (value Map.empty) (isDay (number d, number m, number y))) == 1
    [ (d, m, y) | y <- [-4, 0, 1900, 2000, 2023, 2024], m <- [0 .. 13], d <- [0 .. 32]
                , there d m y /= (m `elem` [1 .. 12] && isJust (Time.fromGregorianValid y (fromInteger m) (fromInteger d))) ] `shouldBe` []

  it "works out the parts of a date from those of one nearby" do
    let moved :: Integer -> (Integer, Integer) -> Time.Day -> Maybe (Integer, Integer, Integer)
        moved k range day = case nearby (\_ _ e -> pure e) (\e -> if e == Atom "k" then Just range else Nothing) (Atom "k") (termsOf day) of
          Nothing -> Nothing
          Just act -> let (d, m, y) = runIdentity act; v = value (Map.singleton "k" k) in Just (v d, v m, v y)
    forM_ [(0, 28), (-28, 0)] \range@(low, high) ->
      [ (day, k) | day <- take 1500 days, k <- [low, low + 9 .. high] <> [high], moved k range day /= Just (partsOf (Time.addDays k day)) ] `shouldBe` []
    -- too far for one month to end in between
    moved 29 (0, 29) (Time.fromGregorian 2024 1 31) `shouldBe` Nothing

  it "puts dates in the order of their parts" do
    let near = take 40 days <> [ Time.fromGregorian y m d | y <- [1896, 1897], (m, d) <- [(1, 31), (2, 1), (2, 28), (12, 31)] ]
        dated day = Dated (number (serialOfDay day)) (termsOf day) Nothing
    [ (a, b) | a <- near, b <- near, or [ value Map.empty fact /= 1 | SList [Atom "assert", fact] <- orderOfDates [dated a, dated b] ] ] `shouldBe` []

  describe "the clocks of a time zone" do
    -- one that never changes, one each side of the equator, one that changes by
    -- half an hour, and one that skipped a whole day
    forM_ ["Asia/Singapore", "Europe/London", "America/New_York", "Australia/Lord_Howe", "Pacific/Apia"] \zone ->
      it ("are as far from UTC as those of the evaluator, at each change and in between: " <> Text.unpack zone) do
        let tz = maybe (error "no such time zone") id (tryLoadTZPure zone)
            (_, ofMoment, _, ofClock) = zoneFunctions zone tz
            hours = [ Time.addUTCTime (3600 * fromInteger h) (Time.UTCTime (Time.fromGregorian 1965 1 1) 0) | h <- [0 .. 24 * 366 * 75] ]
            offset = TZ.timeZoneForUTCTime tz
            changes = [ t | (t, t') <- zip hours (drop 1 hours), offset t /= offset t' ]
            moments = every 9973 hours <> [ Time.addUTCTime by t | t <- changes, by <- [-7201, -7200, -3601, -1, 0, 1, 1799, 1800, 3599, 3600, 3601, 7199, 7200, 10801] ]
            shown (Time.UTCTime day time) = Time.LocalTime day (Time.timeToTimeOfDay time)
            seconds a b = toRational (Time.diffUTCTime a b) / 86400
        [ t | t <- moments, applied ofMoment (serialOfTime t) /= seconds (Time.localTimeToUTC Time.utc (TZ.utcToLocalTimeTZ tz t)) t ] `shouldBe` []
        -- where one time is shown twice or never, what the evaluator takes it for
        [ t | t <- moments, applied ofClock (serialOfTime t) /= seconds t (TZ.localTimeToUTCTZ tz (shown t)) ] `shouldBe` []
        [ t | t <- moments, timeOfSerial (serialOfTime t) /= t ] `shouldBe` []

  describe "the 400 years a question is asked in" do
    let int name = SList [Atom "declare-const", Atom name, Atom "Int"]
        parts = [ int "|n|", int "|d|", int "|m|", int "|y|", assert' (sameDay (Atom "|n|") (Atom "|d|", Atom "|m|", Atom "|y|")) ]
        other = [ int "|n2|", int "|d2|", int "|m2|", int "|y2|", assert' (sameDay (Atom "|n2|") (Atom "|d2|", Atom "|m2|", Atom "|y2|")) ]
        assert' e = SList [Atom "assert", e]
        term t = either (error . Text.unpack) head' (parseSExprs t)
        head' = \case
          e : _ -> e
          [] -> error "no term"
        about dates ts = oneCycle (dates <> map (assert' . term) ts)
    it "are these where nothing changes when every date moves by them" do
      about parts [] `shouldSatisfy` isJust
      about (parts <> other) ["(< |n| |n2|)", "(= (mod |n| 7) 3)", "(= |y2| (+ |y| 18))", "(>= (- |n2| |n|) 30)", "(= (mod |y| 4) 0)"] `shouldSatisfy` isJust
      -- one may move by 400 years as the other does by 800
      about (parts <> other) ["(> (* 2 |n|) |n2|)"] `shouldSatisfy` isJust
      -- one that is named leaves the other free
      about (parts <> other) ["(< |n| 738000)"] `shouldSatisfy` isJust
    it "are any where a date or a year is named, or moves by something else" do
      forM_ ["(< |n| 738000)", "(> |y| 1990)", "(= (mod |n| 11) 3)", "(= (mod |y| 7) 1)", "(= |n| |y|)", "(= |m| |y|)"] \t ->
        (t, isNothing (about parts [t])) `shouldBe` (t, True)
