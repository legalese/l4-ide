module L4.Utils.Calendar (calendarDay) where

import Base
import Data.Time (Day, fromGregorianValid)

-- | The day of a year, a month and a day of the month, if there is one. A month
-- or day too long for an Int is none, and not the one it comes to as an Int.
calendarDay :: Integer -> Integer -> Integer -> Maybe Day
calendarDay year month day = do
  guard (month `elem` [1 .. 12] && day `elem` [1 .. 31])
  fromGregorianValid year (fromInteger month) (fromInteger day)
