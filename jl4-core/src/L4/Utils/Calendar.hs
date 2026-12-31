module L4.Utils.Calendar (calendarDay, formatDateIso, formatDateParts) where

import Base
import qualified Base.Text as Text
import Data.Time (Day, fromGregorianValid, toGregorian)

-- | The day of a year, a month and a day of the month, if there is one. A month
-- or day too long for an Int is none, and not the one it comes to as an Int.
calendarDay :: Integer -> Integer -> Integer -> Maybe Day
calendarDay year month day = do
  guard (month `elem` [1 .. 12] && day `elem` [1 .. 31])
  fromGregorianValid year (fromInteger month) (fromInteger day)

-- | A date as text: 2024-02-29.
formatDateIso :: Day -> Text
formatDateIso date =
  let (year, month, day) = toGregorian date
   in formatDateParts year (toInteger month) (toInteger day)

formatDateParts :: Integer -> Integer -> Integer -> Text
formatDateParts year month day =
  pad 4 year <> "-" <> pad 2 month <> "-" <> pad 2 day
  where
    pad width v =
      let raw = Text.textShow v
      in if Text.length raw >= width
           then raw
           else Text.replicate (width - Text.length raw) "0" <> raw
