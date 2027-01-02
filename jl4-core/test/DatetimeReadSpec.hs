{-# LANGUAGE OverloadedStrings #-}
-- | The one reader of a DATETIME from text (card Z1b, option B, accepted by
-- Meng 2026-12-04): the instant the text names and the zone the DATETIME
-- carries, in a document that declares a time zone and in one that does not.
-- The forms the card leaves to the builder are decided by Claude 2026-12-05,
-- pending Meng's review; the corpus files @datetime-read-zone-*.l4@ read the
-- same rows through @TODATETIME@ and @JSONDECODE@.
module DatetimeReadSpec (spec) where

import Data.Either (isRight)
import Data.Maybe (isJust, isNothing)
import Data.Text (Text)
import qualified Data.Text as Text
import Data.Time (TimeOfDay (..), UTCTime (..), fromGregorian, secondsToDiffTime)
import Test.Hspec

import L4.EvaluateLazy (parseFixedNow)
import L4.EvaluateLazy.Machine (directDateText, directTimeText, jsonTimeText, parseTimeText, readDatetime)

-- | The instant, in UTC.
at :: Integer -> Int -> Int -> Int -> Int -> Int -> UTCTime
at y m d h mi s = UTCTime (fromGregorian y m d) (secondsToDiffTime (fromIntegral (h * 3600 + mi * 60 + s)))

-- | Whether the text is refused with a reason that contains the words.
refusedWith :: Either Text a -> Text -> Bool
refusedWith (Left reason) words' = words' `Text.isInfixOf` reason
refusedWith (Right _) _ = False

spec :: Spec
spec = describe "readDatetime (card Z1b)" do
  let singapore = readDatetime (Just "Asia/Singapore")
      chicago = readDatetime (Just "America/Chicago")
      none = readDatetime Nothing
      unknown = readDatetime (Just "Nowhere/Land")

  describe "an instant with no zone name takes the document's zone" do
    it "Z, in Singapore" do
      singapore "2026-01-31T10:30:00Z" `shouldBe` Right (at 2026 1 31 10 30 0, "Asia/Singapore")
    it "an offset, in Singapore" do
      singapore "2026-01-31T10:30:00+08:00" `shouldBe` Right (at 2026 1 31 2 30 0, "Asia/Singapore")
    it "UTC, GMT and a space and UTC" do
      mapM_ (\ t -> singapore t `shouldBe` Right (at 2026 1 31 10 30 0, "Asia/Singapore"))
        ["2026-01-31T10:30:00UTC", "2026-01-31T10:30:00GMT", "2026-01-31 10:30:00 UTC", "2026-01-31T10:30:00 UTC", "2026-01-31 10:30Z"]
    it "in a document with no zone, Etc/UTC" do
      none "2026-01-31T10:30:00Z" `shouldBe` Right (at 2026 1 31 10 30 0, "Etc/UTC")
      none "2026-01-31T10:30:00+08:00" `shouldBe` Right (at 2026 1 31 2 30 0, "Etc/UTC")
    it "even in a document whose zone the list does not have" do
      unknown "2026-01-31T10:30:00Z" `shouldBe` Right (at 2026 1 31 10 30 0, "Nowhere/Land")

  describe "a name keeps its zone, whatever the document's" do
    it "after an offset or Z, in brackets" do
      singapore "2026-07-01T04:00:00Z[America/Chicago]" `shouldBe` Right (at 2026 7 1 4 0 0, "America/Chicago")
      none "2026-07-01T23:00:00+08:00[Asia/Singapore]" `shouldBe` Right (at 2026 7 1 15 0 0, "Asia/Singapore")
    it "after a space, on a time with seconds" do
      singapore "2026-01-31 10:30:00 Asia/Tokyo" `shouldBe` Right (at 2026 1 31 1 30 0, "Asia/Tokyo")
      unknown "2026-01-31 10:30:00 Asia/Tokyo" `shouldBe` Right (at 2026 1 31 1 30 0, "Asia/Tokyo")
    it "in brackets with no offset (D5)" do
      singapore "2026-07-01T23:00:00[Asia/Singapore]" `shouldBe` Right (at 2026 7 1 15 0 0, "Asia/Singapore")
      none "2026-07-01T23:00:00[America/Chicago]" `shouldBe` Right (at 2026 7 2 4 0 0, "America/Chicago")

  describe "no zone and no offset is a clock reading in the document's zone" do
    it "Singapore: 10:30 is 02:30 UTC" do
      singapore "2026-01-31T10:30:00" `shouldBe` Right (at 2026 1 31 2 30 0, "Asia/Singapore")
      singapore "2026-01-31 10:30" `shouldBe` Right (at 2026 1 31 2 30 0, "Asia/Singapore")
    it "no zone: UTC, spelt Etc/UTC" do
      none "2026-01-31T10:30:00" `shouldBe` Right (at 2026 1 31 10 30 0, "Etc/UTC")
    it "Chicago, in summer and in winter" do
      chicago "2026-07-01T23:00:00" `shouldBe` Right (at 2026 7 2 4 0 0, "America/Chicago")
      chicago "2026-01-01T23:00:00" `shouldBe` Right (at 2026 1 2 5 0 0, "America/Chicago")
    it "a time after 2037 in a zone that does not change its clocks" do
      singapore "2040-07-01T23:00:00" `shouldBe` Right (at 2040 7 1 15 0 0, "Asia/Singapore")
      none "2040-07-01T23:00:00" `shouldBe` Right (at 2040 7 1 23 0 0, "Etc/UTC")

  describe "a refusal is never a wrong time (D2)" do
    it "a local time the document's zone skips" do
      chicago "2026-03-08T02:30:00" `shouldSatisfy` (`refusedWith` "does not exist in America/Chicago, the time zone of the document")
    it "a local time the document's zone has twice, which names both offsets" do
      chicago "2026-11-01T01:30:00" `shouldSatisfy` (`refusedWith` "occurs twice in America/Chicago, the time zone of the document, at -05:00 and -06:00")
    it "the last second of 2037 is read; the first of 2038 is not" do
      chicago "2037-12-31T17:59:59" `shouldBe` Right (at 2037 12 31 23 59 59, "America/Chicago")
      chicago "2037-12-31T18:00:00" `shouldSatisfy` (`refusedWith` "cannot be relied on after 2037 for America/Chicago, the time zone of the document")
    it "the same local times with the zone's name after them, and in brackets" do
      none "2026-03-08 02:30:00 America/Chicago" `shouldSatisfy` (`refusedWith` "does not exist in America/Chicago")
      none "2026-11-01 01:30:00 America/Chicago" `shouldSatisfy` (`refusedWith` "occurs twice in America/Chicago")
      none "2026-03-08T02:30:00[America/Chicago]" `shouldSatisfy` (`refusedWith` "does not exist in America/Chicago")
      none "2026-11-01T01:30:00[America/Chicago]" `shouldSatisfy` (`refusedWith` "occurs twice in America/Chicago")
      none "2040-07-01T23:00:00[America/Chicago]" `shouldSatisfy` (`refusedWith` "cannot be relied on after 2037 for America/Chicago")
    it "an instant is never skipped: Z and an offset are read in Chicago" do
      chicago "2026-03-08T02:30:00Z" `shouldBe` Right (at 2026 3 8 2 30 0, "America/Chicago")
      chicago "2040-07-01T23:00:00Z" `shouldBe` Right (at 2040 7 1 23 0 0, "America/Chicago")

  describe "the second 60 is not read as a local time" do
    it "refuses it with no zone, after a space, and in brackets; the second 59 is read" do
      singapore "2026-01-31T23:59:60" `shouldSatisfy` (`refusedWith` "the second 60 is not read as a local time")
      singapore "2026-01-31 23:59:60 Asia/Tokyo" `shouldSatisfy` (`refusedWith` "the second 60 is not read as a local time")
      singapore "2026-07-01T23:59:60[Asia/Singapore]" `shouldSatisfy` (`refusedWith` "the second 60 is not read as a local time")
      none "2026-01-31T23:59:60" `shouldSatisfy` (`refusedWith` "the second 60 is not read as a local time")
    it "refuses it at an ordinary minute too, in every spelling of a local time (the time library rolls it into the next minute)" do
      mapM_ (\ t -> do
          singapore t `shouldSatisfy` (`refusedWith` "the second 60 is not read as a local time")
          none t `shouldSatisfy` (`refusedWith` "the second 60 is not read as a local time"))
        [ "2026-01-31T10:30:60", "2026-01-31T10:30:60.5", "2026-01-31 10:30:60 Asia/Tokyo", "2026-01-31T10:30:60[Asia/Singapore]", "2026-01-31T10:30:60.5[Asia/Singapore]"
        , "2026-01-31T23:59:60[America/Chicago]", "2026-12-31T23:59:60[Asia/Singapore]" ]
      singapore "2026-01-31T23:59:59" `shouldBe` Right (at 2026 1 31 15 59 59, "Asia/Singapore")

  describe "a second 60 is the second after it, where the text fixes an instant, and in a TIME (legalese/l4-ide#1739)" do
    it "with Z, UTC, GMT or an offset, and with a zone's name after an offset" do
      mapM_ (\ t -> singapore t `shouldBe` Right (at 2017 1 1 0 0 0, "Asia/Singapore"))
        [ "2016-12-31T23:59:60Z", "2016-12-31T23:59:60UTC", "2016-12-31T23:59:60GMT", "2016-12-31 23:59:60Z", "2016-12-31 23:59:60 UTC", "2016-12-31 23:59:60 GMT"
        , "2017-01-01T07:59:60+08:00", "2017-01-01T07:59:60+0800", "2016-12-31T18:59:60-05:00", "2017-01-01T07:59:60+08:00[Asia/Singapore]" ]
      none "2016-12-31T12:30:60Z" `shouldBe` Right (at 2016 12 31 12 31 0, "Etc/UTC")
      none "2016-12-31T23:59:60.5Z" `shouldBe` none "2017-01-01T00:00:00.5Z"
    it "in the time that the program is told it is" do
      parseFixedNow "2016-12-31T23:59:60Z" `shouldBe` Just (at 2017 1 1 0 0 0)
    it "in a TIME, by each of its readers" do
      mapM_ (\ read' -> do
          read' "12:30:60" `shouldBe` Just (TimeOfDay 12 31 0)
          read' "12:59:60" `shouldBe` Just (TimeOfDay 13 0 0)
          read' "12:30:60.5" `shouldBe` Just (TimeOfDay 12 31 0.5)
          -- one whole day, as TIME_FROM_SERIAL 1 is
          read' "23:59:60" `shouldBe` Just (TimeOfDay 23 59 60))
        [parseTimeText, jsonTimeText, directTimeText]
      jsonTimeText "2:5:60" `shouldBe` Just (TimeOfDay 2 6 0)
      directTimeText "12:30:60+08:00" `shouldBe` Just (TimeOfDay 12 31 0)

  describe "a name with no Area/City form fixes no instant, and a space and GMT is a space and UTC" do
    it "refuses the list's names with no slash, other than UTC and GMT, after a space and in brackets with no offset" do
      mapM_ (\ name -> do
          singapore ("2026-01-31 10:30:00 " <> name) `shouldSatisfy` (`refusedWith` ("the time zone name '" <> name <> "' is not read"))
          singapore ("2026-07-01T23:00:00[" <> name <> "]") `shouldSatisfy` (`refusedWith` ("the time zone name '" <> name <> "' is not read")))
        ["EST", "CET", "MST", "HST", "EET", "WET", "MET", "Zulu", "UCT", "Universal", "Factory", "EST5EDT", "Japan", "Singapore"]
    it "keeps such a name after an offset, where the offset fixes the instant" do
      singapore "2026-07-01T23:00:00+02:00[CET]" `shouldBe` Right (at 2026 7 1 21 0 0, "CET")
      singapore "2026-01-31T10:30:00-05:00[EST]" `shouldBe` Right (at 2026 1 31 15 30 0, "EST")
    it "reads UTC and GMT after a space as an instant in the document's zone" do
      mapM_ (\ t -> singapore t `shouldBe` Right (at 2026 1 31 10 30 0, "Asia/Singapore"))
        ["2026-01-31 10:30:00 UTC", "2026-01-31 10:30:00 GMT", "2026-01-31T10:30:00 GMT", "2026-01-31 10:30 GMT"]
      none "2026-01-31 10:30:00 GMT" `shouldBe` Right (at 2026 1 31 10 30 0, "Etc/UTC")
    it "reads UTC and GMT in brackets with no offset as local times in that zone" do
      singapore "2026-07-01T23:00:00[UTC]" `shouldBe` Right (at 2026 7 1 23 0 0, "UTC")
      singapore "2026-07-01T23:00:00[GMT]" `shouldBe` Right (at 2026 7 1 23 0 0, "GMT")

  describe "a document zone the list does not have (D6)" do
    it "refuses a time with no zone, naming the zone, and does not read it as UTC" do
      unknown "2026-01-31T10:30:00" `shouldSatisfy` (`refusedWith` "'Nowhere/Land', which is not an IANA time zone name this program knows")
      unknown "2026-01-31 10:30" `shouldSatisfy` (`refusedWith` "Nowhere/Land")

  describe "what is refused in every document" do
    it "an abbreviation, a name after a time with no seconds, an unknown name" do
      none "2026-01-31T10:30:00CST" `shouldSatisfy` (`refusedWith` "the time zone abbreviation 'CST' is not read")
      none "2026-01-31 10:30:00 CST" `shouldSatisfy` (`refusedWith` "the time zone abbreviation 'CST' is not read")
      none "2026-01-31 10:30 Asia/Tokyo" `shouldSatisfy` (`refusedWith` "Could not parse datetime string")
      none "2026-07-01T23:00:00[Nowhere/Land]" `shouldSatisfy` (`refusedWith` "'Nowhere/Land' is not an IANA time zone name")
    it "an offset that is not the zone's, a space before the bracket, an offset in the brackets" do
      none "2026-07-01T23:00:00+09:00[Asia/Singapore]" `shouldSatisfy` (`refusedWith` "is not the offset of Asia/Singapore")
      none "2026-07-01T23:00:00 [Asia/Singapore]" `shouldSatisfy` (`refusedWith` "Could not parse datetime string")
      none "2026-07-01T23:00:00+08:00[+08:00]" `shouldSatisfy` (`refusedWith` "is not an IANA time zone name")

  describe "an offset no clock has (legalese/l4-ide#1618)" do
    let outOfRange = ["+80:00", "+8000", "+99:99", "+14:01", "+1401", "+15:00", "-12:01", "-13:00", "-23:59", "+24:00", "+08:60", "+08:75", "+0875"]
        inRange = ["+14:00", "+1400", "+08:00", "+00:00", "-00:00", "-12:00", "-1200", "-05:30", "+05:45"]
    it "readDatetime refuses each, with the range" do
      mapM_ (\ o -> none (Text.pack ("2026-01-31T10:30:00" <> o)) `shouldSatisfy` (`refusedWith` "Offsets run from -12:00 to +14:00")) outOfRange
    it "readDatetime reads each offset a clock has" do
      mapM_ (\ o -> none (Text.pack ("2026-01-31T10:30:00" <> o)) `shouldSatisfy` isRight) inRange
    it "the reader of a TIME with an offset refuses what readDatetime refuses and reads what it reads" do
      mapM_ (\ o -> directTimeText (Text.pack ("14:30:00" <> o)) `shouldSatisfy` isNothing) outOfRange
      mapM_ (\ o -> directTimeText (Text.pack ("14:30:00" <> o)) `shouldSatisfy` isJust) inRange
    it "the reader of a DATE with a time after it refuses what readDatetime refuses and reads what it reads" do
      mapM_ (\ o -> directDateText (Text.pack ("2026-01-31T10:30:00" <> o)) `shouldSatisfy` isNothing) outOfRange
      mapM_ (\ o -> directDateText (Text.pack ("2026-01-31 10:30:00" <> o)) `shouldSatisfy` isNothing) outOfRange
      mapM_ (\ o -> directDateText (Text.pack ("2026-01-31T10:30:00" <> o)) `shouldBe` Just (fromGregorian 2026 1 31)) inRange
    it "a TIME or a DATE with no offset is read as before" do
      directTimeText "14:30:00" `shouldBe` directTimeText "14:30:00Z"
      directDateText "2026-01-31T10:30:00Z" `shouldBe` Just (fromGregorian 2026 1 31)
