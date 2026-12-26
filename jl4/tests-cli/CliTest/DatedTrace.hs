-- | Black-box tests for Time Units U4 (accepted 2026-12-02). A #TRACE that
-- starts at a DATE is a dated trace, run on the day serials DATE_SERIAL
-- counts in (1 June 2026 is 740132) and printed in dates.
--
-- Condition 2: every instant @l4 run@ prints for a dated trace is a date with
-- its weekday. The corpus file runs every shape the dated printer covers: a
-- residual after events and with none, a BEFORE date, a window not yet open,
-- RAND, ROR, an EVERY roll call, breaches, an early act, a time of day, each
-- form of start, and a start that cannot be worked out. A path that skipped
-- the renderer would print a six-digit serial, which the first test finds
-- wherever it lands.
--
-- Conditions 5 and 7: a dated trace runs exactly as its DATE_SERIAL twin, the
-- same file with each start and each time written in the trace wrapped in
-- DATE_SERIAL, which is a number trace. @l4 run --json@ prints the value the
-- evaluator holds, so the two must give the same values, one for one. Its
-- notes are the text @l4 run@ prints, dated on the dated trace: written back
-- as serials, they must be the twin's, except the note only a dated trace
-- whose start cannot be worked out carries.
module CliTest.DatedTrace (spec, fixtures) where

import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as KeyMap
import Control.Monad (guard)
import Data.Char (isDigit)
import Data.Foldable (toList)
import Data.List (isInfixOf)
import Data.Maybe (listToMaybe)
import Data.Time (fromGregorianValid)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Text
import qualified Data.Text.IO as Text
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

import CliTest.Common
import L4.Instant (dayNumberFromDay)

datedTrace :: FilePath
datedTrace = "examples" </> "ok" </> "dated-trace.l4"

fixtures :: [FilePath]
fixtures = [datedTrace]

-- | Every run of six digits or more. A date, a time and a source position
-- are all shorter.
serials :: String -> [String]
serials s = case dropWhile (not . isDigit) s of
  "" -> []
  s' -> let (ds, rest) = span isDigit s' in [ ds | length ds >= 6 ] <> serials rest

-- | The DATE_SERIAL twin of a dated trace file, line for line: each #TRACE's
-- start, each event's time and each WAITUNTIL's date wrapped in
-- DATE_SERIAL. Only the time after an event's last @AT@ is wrapped, so a
-- date in the action itself is left alone.
twinOf :: Text.Text -> Text.Text
twinOf = Text.unlines . map twinLine . Text.lines
  where
    twinLine l
      | "#TRACE " `Text.isPrefixOf` l
      , Just body <- Text.stripSuffix " WITH" l
      , (pre, start) <- Text.breakOnEnd " AT " body
      , not (Text.null pre)
      = pre <> "(DATE_SERIAL (" <> start <> ")) WITH"
      -- an event line: every stamp on it, so both branches of an IF are
      -- wrapped (an action's own input may be a date already wrapped)
      | " DOES " `Text.isInfixOf` l = wrapAfter "AT " l
      -- a WAITUNTIL line: every date on it, a WHERE-bound one too
      | "WAITUNTIL" `Text.isInfixOf` l = wrapAfter "" l
      | otherwise = l
    -- marker (YMD y m d) -> marker (DATE_SERIAL (YMD y m d)), each time;
    -- YMD's inputs hold no bracket
    wrapAfter marker t = case Text.breakOn (marker <> "(YMD ") t of
      (pre, rest)
        | Text.null rest -> t
        | otherwise ->
            let (inner, post) = Text.breakOn ")" (Text.drop (Text.length marker) rest)
            in pre <> marker <> "(DATE_SERIAL " <> inner <> "))" <> wrapAfter marker (Text.drop 1 post)

-- | The results of @l4 run --json@: each one's value, and its notes, each
-- passed through the function given. The source range is left out: the twin
-- is another file.
resultsOf :: (Text.Text -> [Text.Text]) -> String -> [(Maybe Aeson.Value, Maybe Aeson.Value, [Text.Text])]
resultsOf onNote out = case Aeson.decodeStrict (Text.encodeUtf8 (Text.pack out)) of
  Just (Aeson.Object o) | Just (Aeson.Array rs) <- KeyMap.lookup "results" o -> map one (toList rs)
  _ -> []
  where
    one = \ case
      Aeson.Object r ->
        ( KeyMap.lookup "kind" r, KeyMap.lookup "value" r
        , case KeyMap.lookup "notes" r of
            Just (Aeson.Array ns) -> concat [ onNote n | Aeson.String n <- toList ns ]
            _ -> [] )
      v -> (Nothing, Just v, [])

-- | A contract run by a trace whose second event is dated before its first.
orderSource :: Text.Text -> Text.Text -> Text.Text -> Text.Text
orderSource start shipped delivered = Text.unlines
  [ "IMPORT prelude"
  , "IMPORT daydate"
  , ""
  , "DECLARE Person IS ONE OF Buyer, Seller"
  , "DECLARE Action IS ONE OF ship, deliver"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`chain` MEANS PARTY Buyer MUST ship WITHIN 10 HENCE (PARTY Seller MUST deliver WITHIN 5)"
  , ""
  , "#TRACE `chain` AT " <> start <> " WITH"
  , "  PARTY Buyer DOES ship AT " <> shipped
  , "  PARTY Seller DOES deliver AT " <> delivered
  ]

-- | A contract FULFILLED by its first two events, with a third written after
-- them and dated before both; each time passed through the function given.
lateSource :: (Text.Text -> Text.Text) -> Text.Text
lateSource at = Text.unlines
  [ "IMPORT prelude"
  , "IMPORT daydate"
  , ""
  , "DECLARE Person IS ONE OF Buyer, Seller"
  , "DECLARE Action IS ONE OF pay, deliver"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`pay then deliver` MEANS PARTY Buyer MUST pay WITHIN 14 HENCE (PARTY Seller MUST deliver WITHIN 3)"
  , ""
  , "#TRACE `pay then deliver` AT " <> at "(YMD 2026 6 1)" <> " WITH"
  , "  PARTY Buyer DOES pay AT " <> at "(YMD 2026 6 10)"
  , "  PARTY Seller DOES deliver AT " <> at "(YMD 2026 6 12)"
  , "  PARTY Buyer DOES pay AT " <> at "(YMD 2026 6 2)"
  ]

-- | A dated trace whose one event is an EVENT built outside it, with a
-- number as its time.
prebuiltSource :: Text.Text
prebuiltSource = Text.unlines
  [ "IMPORT prelude"
  , "IMPORT daydate"
  , ""
  , "DECLARE Person IS ONE OF Buyer, Seller"
  , "DECLARE Action IS ONE OF pay HAS amount IS A NUMBER"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`pay` MEANS PARTY Buyer MUST pay 100 WITHIN 14"
  , ""
  , "early MEANS EVENT Buyer (pay 100) 10"
  , ""
  , "#TRACE `pay` AT (YMD 2026 6 1) WITH"
  , "  early"
  ]

-- | A dated note as its twin prints it: each @YYYY-MM-DD, Weekday@ written
-- back as the day serial it names. The note about a start that cannot be
-- worked out is dropped: only a dated trace says it.
undated :: Text.Text -> [Text.Text]
undated n
  | "This #TRACE starts at a date that could not be worked out" `Text.isPrefixOf` n = []
  | otherwise = [go n]
  where
    go t = case Text.uncons t of
      Nothing -> t
      Just (c, rest)
        | Just (serial, more) <- dateAt t -> Text.pack (show serial) <> go more
        | otherwise -> Text.cons c (go rest)
    dateAt t = do
      let (ymd, tl) = Text.splitAt 10 t
      [y, m, d] <- Just (Text.splitOn "-" ymd)
      guard (map Text.length [y, m, d] == [4, 2, 2] && Text.all isDigit (y <> m <> d))
      rest <- listToMaybe [ r | w <- weekdays, Just r <- [Text.stripPrefix (", " <> w) tl] ]
      day <- fromGregorianValid (read (Text.unpack y)) (read (Text.unpack m)) (read (Text.unpack d))
      pure (dayNumberFromDay day, rest)
    weekdays = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]

spec :: FilePath -> Spec
spec bin = describe "dated traces (Time Units U4)" $ do
  it "l4 run prints every instant of a dated trace as a date, and no day number" $ do
    Output code sout serr <- runL4 bin ["run", datedTrace]
    (code, serr) `shouldBe` (ExitSuccess, serr)
    -- the run happened: the ruling's own example, 30 June 2026, a Tuesday
    sout `shouldSatisfy` ("BEFORE 2026-06-30, Tuesday" `isInfixOf`)
    serials (sout <> serr) `shouldBe` []

  it "runs exactly as its DATE_SERIAL twin: l4 run --json gives the same results, one for one" $
    withSystemTempDirectory "l4-dated-twin" \ work -> do
      src <- Text.readFile datedTrace
      let twinFile = work </> "dated-trace.l4"
          traces = length (filter ("#TRACE " `Text.isPrefixOf`) (Text.lines src))
      Text.writeFile twinFile (twinOf src)
      Output c1 dated _ <- runL4 bin ["run", "--json", datedTrace]
      Output c2 twin _ <- runL4 bin ["run", "--json", twinFile]
      (c1, c2) `shouldBe` (ExitSuccess, ExitSuccess)
      -- both ran every trace, and the twin is a number trace: its stamps
      -- are serials
      (length (resultsOf pure dated), length (resultsOf pure twin)) `shouldBe` (traces, traces)
      Text.count "DATE_SERIAL" (twinOf src) - Text.count "DATE_SERIAL" src `shouldSatisfy` (> traces)
      -- the dated run's notes hold dates, and the twin's do not
      concat [ ns | (_, _, ns) <- resultsOf pure dated ] `shouldSatisfy` any ("2026-06-02, Tuesday" `Text.isInfixOf`)
      resultsOf undated dated `shouldBe` resultsOf pure twin

  -- A dated trace's events run in the order they are written, so one dated
  -- before the clock is refused, loudly; the same trace started at a number
  -- runs as it always did (condition 5).
  it "refuses a dated trace whose events are out of date order, and leaves its number twin alone" $
    withSystemTempDirectory "l4-dated-order" \ work -> do
      let dated = work </> "order.l4"
          number = work </> "order-number.l4"
          serial d = "(DATE_SERIAL " <> d <> ")"
      Text.writeFile dated (orderSource "(YMD 2026 6 1)" "(YMD 2026 6 3)" "(YMD 2026 6 2)")
      Text.writeFile number (orderSource (serial "(YMD 2026 6 1)") (serial "(YMD 2026 6 3)") (serial "(YMD 2026 6 2)"))
      Output c1 out1 err1 <- runL4 bin ["run", dated]
      Output c2 out2 err2 <- runL4 bin ["run", number]
      (c1 /= ExitSuccess, c2) `shouldBe` (True, ExitSuccess)
      (out1 <> err1) `shouldSatisfy` ("an event at 2026-06-02, Tuesday is written after 2026-06-03, Wednesday" `isInfixOf`)
      -- the twin ran, and was not refused
      out2 `shouldSatisfy` ("Result:" `isInfixOf`)
      (out2 <> err2) `shouldSatisfy` (not . ("date order" `isInfixOf`))
      -- an event out of order after the contract has ended, which no
      -- obligation looks at, is refused too; its twin still runs
      let late = work </> "late.l4"
          lateNumber = work </> "late-number.l4"
      Text.writeFile late (lateSource id)
      Text.writeFile lateNumber (lateSource serial)
      Output c3 out3 err3 <- runL4 bin ["run", late]
      Output c4 out4 err4 <- runL4 bin ["run", lateNumber]
      (c3 /= ExitSuccess, c4) `shouldBe` (True, ExitSuccess)
      (out3 <> err3) `shouldSatisfy` ("an event at 2026-06-02, Tuesday is written after 2026-06-12, Friday" `isInfixOf`)
      out4 `shouldSatisfy` ("Result:" `isInfixOf`)
      (out4 <> err4) `shouldSatisfy` (not . ("date order" `isInfixOf`))
      -- an EVENT built elsewhere with a small number as its time is a day in
      -- the year 0 on a dated trace: refused, saying how to write it
      let prebuilt = work </> "prebuilt.l4"
      Text.writeFile prebuilt prebuiltSource
      Output c5 out5 err5 <- runL4 bin ["run", prebuilt]
      c5 `shouldNotBe` ExitSuccess
      (out5 <> err5) `shouldSatisfy` ("an event at 0000-01-12, Wednesday" `isInfixOf`)
      (out5 <> err5) `shouldSatisfy` ("write that time as DATE_SERIAL (YMD year month day)" `isInfixOf`)
