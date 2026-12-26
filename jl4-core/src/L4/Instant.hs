-- | Instants on a contract's clock, and how they are printed.
--
-- A regulative trace counts time on one clock. A trace started at a NUMBER
-- counts in units nobody has named, and its instants print as numbers. A
-- trace started at a DATE (a "dated trace", Time Units card U4, accepted by
-- Meng 2026-12-02) counts calendar days: inside the machine its instants are
-- still day serials, the scale @DATE_SERIAL@ counts in, but every instant it
-- prints is a date with its weekday, and an instant that is not a whole day
-- also gives its time of day, in UTC, the scale @DATETIME_SERIAL@ counts in
-- (doc/reference/builtins/README.md).
--
-- The serial helpers live here rather than in "L4.EvaluateLazy.Machine"
-- because the printers ("L4.Print", "L4.Lts.List") need them too, and the
-- machine imports the printer, not the other way round.
module L4.Instant
  ( TraceClock (..)
  , isDatedStart
  , renderInstant
  , renderDatedInstant
  , dayNumberFromDay
  , l4EpochDay
  , serialToUTCTime
  , serialFromUTCTime
  , secondsPerDay
  ) where

import Base
import qualified Base.Text as Text
import Data.Fixed (Pico)
import qualified Data.Time as Time

import L4.Annotation (Anno_ (..), getAnno)
import L4.Syntax
import qualified L4.TypeCheck.Environment as TCEnv
import L4.Utils.Ratio (prettyRatio)

-- | Which clock a trace's instants are on.
data TraceClock
  = NumberClock
    -- ^ started at a NUMBER: instants print as the numbers they are
  | DatedClock
    -- ^ started at a DATE: instants are day serials, printed as dates
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | Is this the start of a dated trace? The type checker records it on the
-- start's own node, with the concrete type DATE, when it decides that the
-- trace is dated ('L4.TypeCheck.inferDirective'); a start it checked as a
-- NUMBER carries no such record. Every later reader of a @#TRACE@ asks here:
-- the evaluator ('L4.EvaluateLazy.Machine.evalDirective'), @l4 lts@ and
-- @l4 explore@.
isDatedStart :: Expr Resolved -> Bool
isDatedStart e = case getAnno e of
  Anno {extra = Extension {resolvedInfo = Just (TypeInfo (TyApp _ r []) _)}} ->
    getUnique r == TCEnv.dateUnique
  _ -> False

-- | An instant as the user reads it on that clock.
renderInstant :: TraceClock -> Rational -> Text
renderInstant NumberClock = prettyRatio
renderInstant DatedClock  = renderDatedInstant

-- | A day serial as an ISO date with its weekday, @2026-06-30, Tuesday@; a
-- serial that is not a whole number of days adds its time of day in UTC,
-- @2026-06-30, Tuesday, 13:45 UTC@, with seconds only when there are some.
--
-- The weekday is read from the date itself ('Time.dayOfWeek'), never worked
-- out from the serial: a serial's remainder modulo 7 depends on where the
-- count starts, and the date does not.
renderDatedInstant :: Rational -> Text
renderDatedInstant serial =
  let utc = serialToUTCTime serial
      day = Time.utctDay utc
      date = Text.pack (Time.showGregorian day) <> ", " <> Text.pack (show (Time.dayOfWeek day))
  in if serial == fromInteger (floor serial)
       then date
       else date <> ", " <> timeOfDay (Time.timeToTimeOfDay (Time.utctDayTime utc)) <> " UTC"
 where
  timeOfDay (Time.TimeOfDay h m s) =
    let wholeSeconds = floor s :: Integer
        hm = Text.pack (pad2 h <> ":" <> pad2 m)
    in if s == 0
         then hm
         else if s == fromInteger wholeSeconds
           then hm <> Text.pack (":" <> pad2 (fromInteger wholeSeconds))
           else hm <> Text.pack (":" <> showSeconds s)
  pad2 :: Int -> String
  pad2 n = (if n < 10 then "0" else "") <> show n
  -- a fraction of a second: as many decimals as 'Pico' carries, the trailing
  -- zeros dropped
  showSeconds :: Pico -> String
  showSeconds s =
    let str = show s
        (whole, frac) = break (== '.') str
    in (if length whole < 2 then "0" else "") <> whole <> reverse (dropWhile (== '0') (reverse frac))

-- | The serial of a date: what @DATE_SERIAL@ computes. @0001-01-01@ is 365.
dayNumberFromDay :: Time.Day -> Integer
dayNumberFromDay day =
  Time.diffDays day l4EpochDay - 1

l4EpochDay :: Time.Day
l4EpochDay = Time.fromGregorian 0 1 1

secondsPerDay :: Rational
secondsPerDay = 86400

-- | The serial of an instant in UTC: what @DATETIME_SERIAL@ computes for a
-- UTC instant, and the inverse of 'serialToUTCTime'.
serialFromUTCTime :: Time.UTCTime -> Rational
serialFromUTCTime (Time.UTCTime day dt) =
  fromInteger (dayNumberFromDay day) + toRational dt / secondsPerDay

serialToUTCTime :: Rational -> Time.UTCTime
serialToUTCTime serial =
  -- `floor` (not `properFraction`/`truncate`) so the fractional part is always
  -- in [0,1): `properFraction` truncates toward zero, which for a negative
  -- serial yields a negative `fraction`, hence a negative DiffTime and an
  -- invalid UTCTime. `floor` == `truncate` for all non-negative serials, so
  -- this is behaviour-preserving on every real (all non-negative) input.
  let wholeDays = floor serial :: Integer
      fraction  = serial - fromInteger wholeDays
      day = Time.addDays (wholeDays + 1) l4EpochDay
      seconds :: Pico
      seconds = realToFrac (fraction * secondsPerDay)
  in Time.UTCTime day (realToFrac seconds)
