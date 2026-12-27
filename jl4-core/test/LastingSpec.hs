{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

-- | The library of lasting duties (@jl4-core/libraries/lasting.l4@,
-- specs/todo/LASTING-DUTIES-SPEC.md): the days on which one fails, that a rule with
-- one thing wrong is caught, and what a run says of it.
module LastingSpec (spec) where

import Base

import qualified Base.Text as T
import qualified Data.ByteString as BS
import Data.Char (isDigit)
import Data.Text.Encoding (decodeUtf8)
import Data.Time (UTCTime (..), fromGregorian)
import L4.API.EmbeddedLibraries (lookupEmbeddedLibrary)
import L4.API.VirtualFS (checkWithImports, vfsFromList)
import L4.EvaluateLazy (EvalDirectiveResult (..), EvalDirectiveValue (..), ReductionOutcome (..), execEvalModuleWithEnv, prettyEvalDirectiveResult, resolveEvalConfig)
import L4.Import.Resolution (ResolvedImport (..), TypeCheckWithDepsResult (..))
import L4.Print (prettyNFText)
import L4.TracePolicy (apiDefaultPolicy)
import L4.TypeCheck.Types (CheckResult (..))
import System.Directory (doesFileExist)
import Test.Hspec

spec :: Spec
spec = do
  describe "the days on which it fails" $ do
    it "are what a second program says, for the histories in golden/lasting-cases.l4, in one call and in two" $ do
      (prologue, cases) <- readCases
      length cases `shouldSatisfy` (>= 230)
      results <- ran [] (T.intercalate "\n\n" (prologue : map snd cases))
      let wanted = [ (n, days) | (n, (days, block)) <- zip [1 :: Int ..] cases, l <- T.lines block, "#EVAL " `T.isPrefixOf` l ]
      length results `shouldBe` length wanted
      [ (n, days, text) | ((n, days), (text, _)) <- zip wanted results, failures text /= days ] `shouldBe` []

    for_ wrongCopies \ (what, numbers, right, wrong) ->
      it ("are wrong in a copy of the rule where " <> what) $ do
        (prologue, cases) <- readCases
        library <- maybe (fail "no lasting.l4 in the binary") pure (lookupEmbeddedLibrary "lasting")
        T.count right library `shouldBe` 1
        for_ numbers \ n -> do
          let (days, block) = cases !! (n - 1)
              one = T.unlines (take 2 (T.lines block))
          results <- ran [("wronglasting", T.replace right wrong library)] (T.replace "IMPORT lasting" "IMPORT wronglasting" prologue <> "\n" <> one)
          [ failures text == days | (text, _) <- results ] `shouldBe` [False]

  describe "what a run says of it" $ do
    it "is the failure at once, when the trace ends with the act that makes it" $
      answer quiet ["PARTY Contractor DOES go AT 12"] >>= \ (text, notes) -> (failures text, notes) `shouldBe` ([12], [])
    it "has no note about the rule's own UNTIL or its own duties" $
      answer quiet ["PARTY Contractor DOES go AT 5", "PARTY Contractor DOES stop AT 7", "(WAITUNTIL 21)"] `shouldReturn` ("FULFILLED", [])
    it "keeps the note about an UNTIL that the author wrote, also in the consequence" $ do
      let owed = "UNTIL PARTY School DOES waive\n        PARTY Contractor MUST pay WITHIN 5\n      HENCE PARTY School MUST go WITHIN 3"
      (_, notes) <- answer (lasting "`one failure ends the duty`" owed) ["PARTY Contractor DOES go AT 12", "PARTY Contractor DOES pay AT 13"]
      notes `shouldBe` ["All that an UNTIL or EXPIRES could end was done before the ending came, so it is over, and what would have followed the ending does not start."]
    it "prints an undisturbed duty in three lines" $ do
      (text, notes) <- answer quiet ["(WAITUNTIL 12)"]
      notes `shouldBe` []
      length (T.lines text) `shouldBe` 3
      text `shouldSatisfy` ("PARTY Contractor MAY act PROVIDED FALSE WITHIN 8" `T.isInfixOf`)
    it "prints no more after many renewals, each on the day after the cover ran out" $ do
      results <- ran [] (insurance ("PARTY Employer DOES insure (YMD 2027 12 31) AT YMD 2027 1 20"
        : [ "PARTY Employer DOES insure (YMD " <> T.show y <> " 12 31) AT YMD " <> T.show y <> " 1 1" | y <- [2028 .. 2040 :: Int] ]))
      [ (length (T.lines text), notes) | (text, notes) <- results ] `shouldBe` [(3, [])]
    it "has no note when it is put right with a penalty still to pay" $ do
      (text, notes) <- answer (lasting "`each failure counts`" "PARTY Contractor MUST pay WITHIN 5 LEST BREACH BY Contractor BECAUSE \"x\"") ["PARTY Contractor DOES go AT 12", "PARTY Contractor DOES stop AT 13", "(WAITUNTIL 14)"]
      notes `shouldBe` []
      text `shouldSatisfy` ("MUST pay WITHIN 3" `T.isInfixOf`)

  describe "how it begins" $ do
    let begun how = lastingFrom "3" how "`one failure ends the duty`" "BREACH BY Contractor BECAUSE \"x\""
    it "is refused on another day than the one it is watched from" $
      refusal (begun "`in order until changed`") ["(WAITUNTIL 4)"] `shouldReturnContaining` "began on another day than the one it is watched from"
    it "is refused at once, also in a contract that is ended the same day" $ do
      let ended = "  UNTIL PARTY School DOES waive\n    PARTY Contractor MUST pay WITHIN 50 HENCE again"
          again = T.unlines ["GIVETH A DEONTIC Person Act", "again MEANS", begun "`in order until changed`"]
          (declared, traced) = T.breakOn "#TRACE" (contract ended ["PARTY Contractor DOES pay AT 12", "PARTY School DOES waive AT 12", "(WAITUNTIL 40)"])
      (T.unwords . map prettyEvalDirectiveResult <$> evaluated [] (declared <> again <> traced)) `shouldReturnContaining` "began on another day than the one it is watched from"
    it "asks nothing if there is no day on which it has to be in order" $
      fst <$> answer (T.replace "must be in order through` IS 20" "must be in order through` IS 9" quiet) ["PARTY Contractor DOES go AT 5", "(WAITUNTIL 21)"] `shouldReturn` "FULFILLED"
    it "is refused when nobody says how things stood" $
      refusal (lastingFrom "0" "`no change`" "`one failure ends the duty`" "BREACH BY Contractor BECAUSE \"x\"") ["(WAITUNTIL 4)"] `shouldReturnContaining` "say how things stood on the day"

  describe "cover that runs out" $ do
    let renewed on = answer (T.replace "`at first it is`           IS `in order until changed`" "`at first it is`           IS `in order at least through` 14" quiet) ["PARTY Contractor DOES stop AT " <> on, "(WAITUNTIL 21)"]
    it "can be followed by new cover on the next day" $
      fst <$> renewed "15" `shouldReturn` "FULFILLED"
    it "is a failure on the next day, if nothing came by the end of it" $
      failures . fst <$> renewed "16" `shouldReturn` [15]

  describe "in a contract with a last day" $ do
    let through day body = "  EXPIRES ON " <> day <> "\n" <> T.unlines (map ("  " <>) (T.lines body))
        cover through' = T.replace "`at first it is`           IS `in order until changed`" ("`at first it is`           IS `in order at least through` " <> through') quiet
    it "has cover enough through that day" $
      fst <$> answer (through "15" (cover "15")) ["(WAITUNTIL 40)"] `shouldReturn` "FULFILLED"
    it "fails on that day if the cover ends a day before" $
      failures . fst <$> answer (through "15" (cover "14")) ["(WAITUNTIL 40)"] `shouldReturn` [15]
    it "fails if it is still out of order on that day, and had to be right by then" $
      failures . fst <$> answer (through "10" quiet) ["PARTY Contractor DOES go AT 5", "(WAITUNTIL 40)"] `shouldReturn` [10]
    it "is not listed among what was left unfinished" $ do
      (text, notes) <- answer (through "8" quiet) ["PARTY Contractor DOES go AT 5", "(WAITUNTIL 40)"]
      (text, notes) `shouldBe` ("FULFILLED", [])

  describe "as what follows a failure" $ do
    let fence = "  EXPIRES ON 20\n    PARTY Contractor MUST pay WITHIN 5 LEST\n" <> T.unlines (map ("    " <>) (T.lines (T.replace "must be in order through` IS 20" "must be in order through` IS 100" (lastingFrom "5" "`in order until changed`" "`one failure ends the duty`" "BREACH BY Contractor BECAUSE \"x\""))))
    it "is kept when the contract ends, whoever acts then" $
      for_ ["Contractor", "School"] \ who ->
        failures . fst <$> answer fence ["PARTY " <> who <> " DOES go AT 25"] `shouldReturn` [25]
    it "is kept too after an act of the party who failed" $
      failures . fst <$> answer fence ["PARTY Contractor DOES go AT 7", "PARTY Contractor DOES stop AT 8", "PARTY Contractor DOES go AT 24"] `shouldReturn` [24]

  describe "a duty that nobody can do" $ do
    let late provided = "  PARTY Contractor MUST pay " <> provided <> "WITHIN 0 OF (0 MINUS 1) LEST BREACH BY Contractor BECAUSE \"x\""
    it "fails at once if its day is over, with no note" $
      answer (late "PROVIDED FALSE ") [] >>= \ (text, notes) -> (failures text, notes) `shouldBe` ([0], [])
    it "is shown as open until a later event, if its condition only works out to false" $ do
      let words' = "PROVIDED (1 EQUALS 2) "
      answer (late words') [] `shouldReturn` ("PARTY Contractor MUST pay PROVIDED (1 EQUALS 2) WITHIN 0 OF (0 MINUS 1) HENCE FULFILLED LEST (BREACH BY Contractor BECAUSE \"x\")", [])
      (text, notes) <- answer (late words') ["(WAITUNTIL 1)"]
      (failures text, map (T.isInfixOf "so it could never be met in time") notes) `shouldBe` ([0], [True])
    it "waits for its day if that is still to come" $
      fst <$> answer "  PARTY Contractor MUST pay PROVIDED FALSE WITHIN 3 LEST BREACH BY Contractor BECAUSE \"x\"" ["PARTY School DOES go AT 1"]
        `shouldReturn` "PARTY Contractor MUST pay PROVIDED FALSE WITHIN 2 HENCE FULFILLED LEST (BREACH BY Contractor BECAUSE \"x\")"
    it "is noted as before, if somebody could have done it" $ do
      (_, notes) <- answer (late "") ["(WAITUNTIL 1)"]
      map (T.isInfixOf "so it could never be met in time") notes `shouldBe` [True]

  describe "dates" $ do
    it "are taken for every day, with the inputs named" $ do
      results <- ran [] (insurance [ "PARTY Employer DOES insure (YMD 2027 12 31) AT YMD 2027 1 20", "(WAITUNTIL (YMD 2028 1 5))" ])
      map (failures . fst) results `shouldBe` [[740711]] -- 1 January 2028
    it "are asked for, if an act gives a number" $ do
      results <- evaluated [] (T.replace "day THEN `in order only through` day" "day THEN `in order only through` 365" (insurance [ "PARTY Employer DOES insure (YMD 2027 12 31) AT YMD 2027 1 20" ]))
      T.unwords (map prettyEvalDirectiveResult results) `shouldSatisfy` ("write them all in one of the two ways" `T.isInfixOf`)
    it "are asked for, if the first state is given with a number, and refused among numbers" $ do
      atStart <- evaluated [] (T.replace "`at first it is`           IS `out of order`" "`at first it is`           IS `in order at least through` 365" (insurance ["(WAITUNTIL (YMD 2028 1 5))"]))
      among <- refusal (T.replace "`at first it is`           IS `in order until changed`" "`at first it is`           IS `in order at least through` (YMD 2027 12 31)" quiet) ["(WAITUNTIL 4)"]
      [ "write them all in one of the two ways" `T.isInfixOf` t | t <- [T.unwords (map prettyEvalDirectiveResult atStart), among] ] `shouldBe` [True, True]
    it "give no last day where the duty has none" $ do
      results <- ran [] (T.replace "THEN `in order only through` day" "THEN `in order until changed`" (insurance [ "PARTY Employer DOES insure (YMD 2027 12 31) AT YMD 2027 1 20" ]))
      [ T.isInfixOf "PARTY Employer MAY act PROVIDED FALSE HENCE FULFILLED" (T.unwords (T.words text)) | (text, _) <- results ] `shouldBe` [True]
    it "have no end where the duty has none" $ do
      results <- ran [] (insurance [ "PARTY Employer DOES insure `no end` AT YMD 2027 1 20", "(WAITUNTIL (YMD 2090 1 5))" ])
      [ T.isInfixOf "DEONTIC BREACHED" text | (text, _) <- results ] `shouldBe` [False]

quiet :: Text
quiet = lasting "`one failure ends the duty`" "BREACH BY Contractor BECAUSE \"x\""

-- | No works from day 10 to day 20, followed from day 0.
lasting :: Text -> Text -> Text
lasting = lastingFrom "0" "`in order until changed`"

lastingFrom :: Text -> Text -> Text -> Text -> Text
lastingFrom day atFirst broken consequence = T.unlines
  [ "  `lasting duty` WITH"
  , "    `liable, whoever acts`     IS Contractor"
  , "    `what each act changes`    IS effect"
  , "    `watched from`             IS " <> day
  , "    `at first it is`           IS " <> atFirst
  , "    `must be in order from`    IS 10"
  , "    `must be in order through` IS 20"
  , "    `if it is out of order`    IS " <> broken
  , "    `the consequence`          IS"
  , "      " <> consequence ]

contract :: Text -> [Text] -> Text
contract body events = T.unlines (
  [ "IMPORT lasting"
  , "DECLARE Person IS ONE OF Contractor, School"
  , "DECLARE Act IS ONE OF go, stop, pay, waive"
  , "GIVEN act IS AN Act"
  , "GIVETH A Change"
  , "effect act MEANS"
  , "  CONSIDER act"
  , "  WHEN go THEN `out of order`"
  , "  WHEN stop THEN `in order until changed`"
  , "  OTHERWISE `no change`"
  , "GIVETH A DEONTIC Person Act"
  , "c MEANS" ] <> [body, "#TRACE c AT 0 WITH"] <> map ("  " <>) events)

insurance :: [Text] -> Text
insurance events = T.unlines (
  [ "IMPORT lasting"
  , "DECLARE Person IS ONE OF Employer, Insurer"
  , "DECLARE Act IS ONE OF"
  , "    insure HAS `last day of cover` IS A DATE"
  , "    cancel"
  , "GIVEN act IS AN Act"
  , "GIVETH A Change"
  , "effect act MEANS"
  , "  CONSIDER act"
  , "  WHEN insure day THEN `in order only through` day"
  , "  WHEN cancel THEN `out of order`"
  , "GIVETH A DEONTIC Person Act"
  , "c MEANS"
  , "  `lasting duty` WITH"
  , "    `liable, whoever acts`     IS Employer"
  , "    `what each act changes`    IS effect"
  , "    `watched from`             IS YMD 2027 1 1"
  , "    `at first it is`           IS `out of order`"
  , "    `must be in order from`    IS YMD 2027 2 1"
  , "    `must be in order through` IS `no end`"
  , "    `if it is out of order`    IS `one failure ends the duty`"
  , "    `the consequence`          IS BREACH BY Employer BECAUSE \"x\""
  , "#TRACE c AT YMD 2027 1 1 WITH" ] <> map ("  " <>) events)

answer :: Text -> [Text] -> IO (Text, [Text])
answer body events = ran [] (contract body events) >>= \ case
  [r] -> pure r
  rs  -> fail ("expected one answer, got " <> show (length rs))

refusal :: Text -> [Text] -> IO Text
refusal body events = T.unwords . map prettyEvalDirectiveResult <$> evaluated [] (contract body events)

shouldReturnContaining :: HasCallStack => IO Text -> Text -> Expectation
shouldReturnContaining act part = act >>= (`shouldSatisfy` (part `T.isInfixOf`))

evaluated :: [(Text, Text)] -> Text -> IO [EvalDirectiveResult]
evaluated files src = case checkWithImports (vfsFromList files) src of
  Left errs -> fail ("does not check: " <> show errs)
  Right r   -> do
    unless r.tcdSuccess $ fail ("does not check:\n" <> T.unpack src)
    cfg <- resolveEvalConfig (Just (UTCTime (fromGregorian 2026 1 31) 0)) apiDefaultPolicy
    -- each import is evaluated with the ones before it, as @l4 run@ does
    imported <- foldM (\ env ri -> (env <>) . fst <$> execEvalModuleWithEnv cfg ri.riTypeChecked.entityInfo env ri.riTypeChecked.program) mempty r.tcdResolvedImports
    snd <$> execEvalModuleWithEnv cfg r.tcdEntityInfo imported r.tcdModule

-- | Each answer of a module, as it prints, and its notes.
ran :: [(Text, Text)] -> Text -> IO [(Text, [Text])]
ran files src = do
  results <- evaluated files src
  for results \ res -> case res.result of
    Reduction (Reduced nf) -> pure (prettyNFText nf, res.notes)
    other                  -> fail (T.unpack (prettyEvalDirectiveResult res) <> show other)

-- | The days of the breaches that a printed answer names, each once.
failures :: Text -> [Int]
failures text
  | "DEONTIC BREACHED" `T.isPrefixOf` text = nubOrd (sort (mapMaybe dayAfter (T.breakOnAll "BECAUSE \"x\"" flat)))
  | otherwise = []
  where
    flat = T.unwords (T.words text)
    dayAfter (_, rest) = case T.words rest of
      _ : _ : "AT" : day : _ | T.all isDigit day -> Just (read (T.unpack day))
      _ : "AT" : day : _     | T.all isDigit day -> Just (read (T.unpack day))
      _ -> Nothing

-- | The declarations of the cases, and each case: the days on which it fails, and its lines.
readCases :: IO (Text, [([Int], Text)])
readCases = do
  here <- doesFileExist "test/golden/lasting-cases.l4"
  src <- decodeUtf8 <$> BS.readFile (if here then "test/golden/lasting-cases.l4" else "jl4-core/test/golden/lasting-cases.l4")
  let blocks = map T.strip (T.splitOn "\n\n" src)
      isCase b = any (`T.isPrefixOf` b) ["-- fails on ", "-- does not fail"]
      days b = [ read (T.unpack d) | d <- T.split (not . isDigit) (T.takeWhile (/= '\n') b), not (T.null d) ]
      (prologue, cases) = break isCase blocks
  pure (T.intercalate "\n\n" prologue, [ (days b, b) | b <- cases ])

-- | What is wrong, two of the cases that show it, and the change to the library.
wrongCopies :: [(String, [Int], Text, Text)]
wrongCopies =
  [ ("a later day of cover replaces the earlier one", [36, 41]
    , "THEN `the later` before (`the same kind of day` day)"
    , "THEN day")
  , ("the days to put it right are counted from before the first day", [5, 15]
    , "THEN (`the later` day `must be in order from`) PLUS n"
    , "THEN day PLUS n")
  , ("out of order before the first day is a failure at once", [11, 16]
    , "IF now LESS THAN `must be in order from` OR `there is time`"
    , "IF `there is time`")
  , ("nothing is watched after a failure", [18, 41]
    , "ELSE (`the failure` day) RAND `watching on`"
    , "ELSE `the failure` day")
  , ("cover after a failure is taken for cover in time", [229, 239]
    , "(now AT MOST (`due` (last PLUS 1)) AND `puts it right` act now)"
    , "`puts it right` act now")
  , ("putting it right cuts off what follows a failure", [227, 228]
    , "THE TIME OF THE ACTION AT MOST day AND `puts it right`"
    , "`puts it right`")
  , ("cover that runs out has no days to put it right", [7, 19]
    , "LEST `right by the end of` (`due` (last PLUS 1))"
    , "LEST `right by the end of` (last PLUS 1)")
  , ("cover that runs out has to be followed by its own last day", [8, 10]
    , "LEST `right by the end of` (`due` (last PLUS 1))"
    , "LEST `right by the end of` (`due` last)")
  , ("cover that runs out is no failure", [8, 10]
    , "LEST `right by the end of` (`due` (last PLUS 1))"
    , "LEST FULFILLED")
  , ("the consequence is dropped when the contract is ended", [52, 99]
    , "MUST act PROVIDED FALSE WITHIN 0 OF day LEST `the consequence`"
    , "MAY act PROVIDED FALSE WITHIN 0 OF day LEST `the consequence`")
  , ("cover through a day does not cover that day", [12, 102]
    , "IF (`last day` last (`what each act changes` act)) AT LEAST now"
    , "IF (`last day` last (`what each act changes` act)) GREATER THAN now")
  , ("cover through the last day is not enough", [3, 200]
    , "IF last PLUS 1 GREATER THAN `must be in order through`"
    , "IF last GREATER THAN `must be in order through`")
  , ("the last day of the duty does not count", [201, 202]
    , "WITHIN 0 OF `must be in order through`\n"
    , "WITHIN 0 OF (`must be in order through` MINUS 1)\n")
  , ("what is wrong at the start is a failure at once", [1, 5]
    , "OTHERWISE `not in order` (`due` `watched from`)"
    , "OTHERWISE `not in order` `watched from`")
  , ("`in order only through` does not shorten", [12, 18]
    , "WHEN `in order only through` day THEN `the same kind of day` day"
    , "WHEN `in order only through` day THEN `the later` before day")
  , ("cover for a day that is over puts it right", [1, 18]
    , "OTHERWISE (`last day` (now MINUS 1) (`what each act changes` act)) AT LEAST now"
    , "OTHERWISE TRUE")
  ]
