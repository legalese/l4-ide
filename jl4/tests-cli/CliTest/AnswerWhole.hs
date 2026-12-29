-- | Black-box tests for legalese/l4-ide#1485 (old smucclaw/l4-ide#1005): an
-- answer is given whole, and where a limit really stops it, the call fails
-- with the limit's name; it never hands on a null that looks like data.
--
-- A caller that hands the answer on (@l4 batch@, @l4 list-exports@) reads each
-- list cell by cell to the list length limit (100000 cells,
-- @JL4_MAX_LIST_CELLS@), every list to a limit of its own, and a cell takes no
-- level of the cells after it; a value nests to 200 levels. What a limit
-- stopped is a failure that names it. @l4 run@ shows 200 elements of a list
-- (it works out the 201st) and prints it ending in @...@, as it always did,
-- whatever the setting says.
-- A list that is pinned to a date by one of the four forms that set a temporal
-- axis is pinned to the limit of a list whoever asks, and fails where it is
-- longer, so no element of it is read under the ambient date.
module CliTest.AnswerWhole (spec, fixtures) where

import Control.Monad (forM_, (>=>))
import Data.Aeson (Value (..), eitherDecode)
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.Aeson.Key as Key
import qualified Data.ByteString.Lazy.Char8 as BSL8
import Data.Foldable (toList)
import Data.List (isInfixOf, isPrefixOf)
import Data.Maybe (listToMaybe)
import qualified Data.Text as T
import System.Environment (getEnvironment)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import Test.Hspec

import CliTest.Common

dir :: FilePath
dir = "tests-cli" </> "fixtures"

endlessFixture, endlessRows, wholeFixture, wholeRows, edgeRows, nestedRows, schedulesRows, pinnedRows, towerFixture, towerRows, pinnedFixture, prefixFixture, prefixRows :: FilePath
endlessFixture = dir </> "answer-endless.l4"
endlessRows = dir </> "answer-endless-rows.json"
wholeFixture = dir </> "answer-whole.l4"
wholeRows = dir </> "answer-whole-rows.json"
edgeRows = dir </> "answer-whole-edge-rows.json"
nestedRows = dir </> "answer-whole-nested-rows.json"
schedulesRows = dir </> "answer-whole-schedules-rows.json"
pinnedRows = dir </> "answer-pinned-rows.json"
towerFixture = dir </> "refuse-depth-tower.l4"
towerRows = dir </> "refuse-depth-tower-rows.json"
pinnedFixture = dir </> "answer-pinned-250.l4"
prefixFixture = dir </> "answer-pinned-prefix.l4"
prefixRows = dir </> "answer-pinned-prefix-rows.json"

-- | The files these tests read, checked before hspec runs anything.
fixtures :: [FilePath]
fixtures = [endlessFixture, endlessRows, wholeFixture, wholeRows, edgeRows, nestedRows, schedulesRows, pinnedRows, towerFixture, towerRows, pinnedFixture, prefixFixture, prefixRows]

-- | The environment of a run: the parent's, with these set and the clock fixed.
withEnv :: [(String, String)] -> IO (Maybe [(String, String)])
withEnv set = do
  parent <- getEnvironment
  let names = map fst set
  pure (Just (set <> filter ((`notElem` names) . fst) parent))

-- | The rows @l4 batch@ writes, one JSON line each.
rowsOf :: String -> [Value]
rowsOf sout = [ row | l <- map (filter (/= '\r')) (lines sout), Right row <- [eitherDecode (BSL8.pack l)] ]

rowResult :: Value -> Maybe Value
rowResult row = case objField row "output" of
  Just (Array outs) | (o : _) <- toList outs -> objField o "result"
  _ -> Nothing

rowStatus :: Value -> Maybe Value
rowStatus row = objField row "status"

-- | The entry for one export in the line @l4 list-exports@ writes for a file.
exportNamed :: String -> String -> Maybe Value
exportNamed name sout = case lines sout of
  l : _ | Right v <- eitherDecode (BSL8.pack l)
        , Just (Array es) <- objField v "exports"
        , (e : _) <- [ e | e <- toList es, objField e "name" == Just (String (T.pack name)) ] -> Just e
  _ -> Nothing

-- | The numbers of a list answer, or nothing if it is not a list of numbers.
numbersOf :: Value -> Maybe [Value]
numbersOf (Array xs) = traverse (\ case v@(Number _) -> Just v; _ -> Nothing) (toList xs)
numbersOf _ = Nothing

-- | The numbers @n@ down to 1, as a list answer holds them.
descending :: Int -> [Value]
descending n = map (Number . fromIntegral) [n, n - 1 .. 1]

-- | The lines of a result that @l4 run@ prints as a list: the elements, as
-- written between the commas.
printedLists :: String -> [[String]]
printedLists sout =
  [ map (T.unpack . T.strip) (T.splitOn "," (T.pack (drop (length prefix) l)))
  | l <- map (filter (/= '\r')) (lines sout), prefix `isPrefixOf` l ]
  where prefix = "  LIST "

spec :: FilePath -> Spec
spec bin = describe "an answer is given whole, and a limit that stops it is named (legalese/l4-ide#1485)" $ do
  describe "a long list answer" $ do
    forM_ ["count down", "count down in a MAYBE"] \entry ->
      it ("l4 batch gives the numbers whole, for `" <> entry <> "`, however long the list is up to the limit") $ do
        Output _ sout _ <- runL4 bin ["batch", "-c", wholeFixture, "-i", wholeRows, "-e", entry]
        let rows = rowsOf sout
        map rowStatus rows `shouldBe` replicate 3 (Just (String "success"))
        map (rowResult >=> numbersOf) rows `shouldBe` map (Just . descending) [5, 250, 1000]

    it "l4 batch gives a list inside a record whole" $ do
      Output _ sout _ <- runL4 bin ["batch", "-c", wholeFixture, "-i", wholeRows, "-e", "count down in a record"]
      let entries row = rowResult row >>= (`objField` "Roll") >>= (`objField` "entries") >>= numbersOf
          sizes row = rowResult row >>= (`objField` "Roll") >>= (`objField` "size")
          rows = rowsOf sout
      map entries rows `shouldBe` map (Just . descending) [5, 250, 1000]
      map sizes rows `shouldBe` map (Just . Number) [5, 250, 1000]

    it "l4 run shows 200 elements of a list and ends it in ..., as it always did, and whatever JL4_MAX_LIST_CELLS says" $
      forM_ [Nothing, Just "100", Just "100000"] \limit -> do
        env <- withEnv [("JL4_MAX_LIST_CELLS", v) | Just v <- [limit]]
        Output _ sout _ <- runL4WithEnv env bin ["run", wholeFixture]
        case printedLists sout of
          [xs] -> do
            (limit, take 3 xs) `shouldBe` (limit, ["250", "249", "248"])
            (limit, last xs) `shouldBe` (limit, "...")
            (limit, length xs) `shouldBe` (limit, 201)
          other -> expectationFailure ("expected one printed list, got " <> show (length other))

    it "l4 list-exports gives the list of an export with no inputs whole" $ do
      Output _ sout _ <- runL4 bin ["list-exports", wholeFixture]
      let export = exportNamed "all of them" sout
      (export >>= (`objField` "status")) `shouldBe` Just (String "success")
      (export >>= (`objField` "value") >>= numbersOf) `shouldBe` Just (descending 250)

  -- The limit is a number of cells, so lowering it shows where the answer is
  -- stopped without a list of 100000. A row it stops fails, and the message
  -- names the limit; `l4 run` prints what it read and ends in "...". The
  -- batch exits non-zero when a row fails, as it does for any failed row.
  describe "a list past the list length limit" $ do
    it "is not given by l4 batch: the row fails and names the limit, and the rows within it are given" $ do
      env <- withEnv [("JL4_MAX_LIST_CELLS", "100")]
      Output code sout _ <- runL4WithEnv env bin ["batch", "-c", wholeFixture, "-i", wholeRows, "-e", "count down"]
      let rows = rowsOf sout
      map rowStatus rows `shouldBe` [Just (String "success"), Just (String "error"), Just (String "error")]
      (rowResult (rows !! 0) >>= numbersOf) `shouldBe` Just (descending 5)
      forM_ (drop 1 rows) \row -> do
        let message = case rowResult row of
              Just (Object o) | Just (String e) <- KeyMap.lookup (Key.fromString "error") o -> T.unpack e
              _ -> ""
        message `shouldSatisfy` ("the list length limit" `isInfixOf`)
        message `shouldSatisfy` ("more than 100 elements" `isInfixOf`)
        message `shouldSatisfy` ("JL4_MAX_LIST_CELLS" `isInfixOf`)
        -- no null stands in for the rest of the list
        message `shouldNotSatisfy` ("null" `isInfixOf`)
      code `shouldBe` ExitFailure 1

    it "is not given by l4 batch inside a record either" $ do
      env <- withEnv [("JL4_MAX_LIST_CELLS", "100")]
      Output _ sout _ <- runL4WithEnv env bin ["batch", "-c", wholeFixture, "-i", wholeRows, "-e", "count down in a record"]
      map rowStatus (rowsOf sout) `shouldBe` [Just (String "success"), Just (String "error"), Just (String "error")]

    it "is not given by l4 list-exports: the export has an error, which names the limit" $ do
      env <- withEnv [("JL4_MAX_LIST_CELLS", "100")]
      Output _ sout _ <- runL4WithEnv env bin ["list-exports", wholeFixture]
      let export = exportNamed "all of them" sout
      (export >>= (`objField` "status")) `shouldBe` Just (String "error")
      (export >>= (`objField` "error")) `shouldSatisfy` \case
        Just (String e) -> "the list length limit" `T.isInfixOf` e
        _ -> False
      (export >>= (`objField` "value")) `shouldBe` Nothing

    -- the limit is where a list is cut and not a cell beyond it: with a limit of
    -- 100, a list of 99 and a list of 100 are whole, and a list of 101 is not
    it "is a list of more than the limit and no shorter one" $ do
      env <- withEnv [("JL4_MAX_LIST_CELLS", "100")]
      Output _ sout _ <- runL4WithEnv env bin ["batch", "-c", wholeFixture, "-i", edgeRows, "-e", "count down"]
      let rows = rowsOf sout
      map rowStatus rows `shouldBe` [Just (String "success"), Just (String "success"), Just (String "error")]
      map (rowResult >=> numbersOf) (take 2 rows) `shouldBe` map (Just . descending) [99, 100]

    -- every list has the limit to itself: a list of lists is cut where one of
    -- its lists, or it, is longer than the limit, and not where they add up
    it "gives each list of a list of lists the whole limit to itself" $ do
      env <- withEnv [("JL4_MAX_LIST_CELLS", "100")]
      Output _ sout _ <- runL4WithEnv env bin ["batch", "-c", wholeFixture, "-i", nestedRows, "-e", "lists of numbers"]
      let rows = rowsOf sout
          listsOf row = case rowResult row of
            Just (Array xs) -> Just (map numbersOf (toList xs))
            _ -> Nothing
      map rowStatus rows `shouldBe` map (Just . String) ["success", "success", "success", "error", "error"]
      map listsOf (take 3 rows)
        `shouldBe` [ Just (replicate 2 (Just (descending 100)))
                   , Just (replicate 1 (Just (descending 100)))
                   , Just (replicate 100 (Just (descending 2))) ]
      forM_ (drop 3 rows) \row -> case rowResult row of
        Just (Object o) | Just (String e) <- KeyMap.lookup (Key.fromString "error") o ->
          T.unpack e `shouldSatisfy` ("more than 100 elements" `isInfixOf`)
        other -> expectationFailure ("expected an error row, got " <> take 300 (show other))

    -- the lists of an answer are counted together, to a hundred times the
    -- limit: a schedule of schedules, 40 tenants of 120 lines, comes back
    -- whole at the default limit, and so does a hundred of a thousand
    it "gives a schedule of schedules whole at the default limit" $ do
      Output code sout _ <- runL4 bin ["batch", "-c", wholeFixture, "-i", schedulesRows, "-e", "lists of numbers"]
      let rows = rowsOf sout
          listsOf row = case rowResult row of
            Just (Array xs) -> Just (map numbersOf (toList xs))
            _ -> Nothing
      map rowStatus rows `shouldBe` replicate 2 (Just (String "success"))
      map listsOf rows
        `shouldBe` [ Just (replicate 40 (Just (descending 120)))
                   , Just (replicate 100 (Just (descending 1000))) ]
      code `shouldBe` ExitSuccess

    it "takes only a whole number for the limit: anything else leaves the default" $
      forM_ ["abc", "0", "-5", "0x64", " 100", "100.5"] \value -> do
        env <- withEnv [("JL4_MAX_LIST_CELLS", value)]
        Output _ sout _ <- runL4WithEnv env bin ["batch", "-c", wholeFixture, "-i", wholeRows, "-e", "count down"]
        (value, map rowStatus (rowsOf sout)) `shouldBe` (value, replicate 3 (Just (String "success")))

  -- Each list has the limit to itself, so a list of endless lists would be read
  -- to the limit for each of them, and never finish. All the lists of an answer
  -- are counted together, to a hundred times the limit (a million at most), and
  -- an answer with more is refused.
  describe "a list of endless lists" $ do
    it "is refused by l4 batch in the time it takes to read the cells and no longer, and printed cut by l4 run" $ do
      env <- withEnv [("JL4_MAX_LIST_CELLS", "100")]
      Output code sout _ <- runL4WithEnv env bin ["batch", "-c", endlessFixture, "-i", endlessRows, "-e", "lists without end"]
      case rowsOf sout of
        [row] -> do
          rowStatus row `shouldBe` Just (String "error")
          case rowResult row of
            Just (Object o) | Just (String e) <- KeyMap.lookup (Key.fromString "error") o -> do
              T.unpack e `shouldSatisfy` ("more than 10000 elements together" `isInfixOf`)
              T.unpack e `shouldSatisfy` ("JL4_MAX_LIST_CELLS" `isInfixOf`)
            other -> expectationFailure ("expected an error row, got " <> take 300 (show other))
        other -> expectationFailure ("expected one row, got " <> show (length other))
      code `shouldBe` ExitFailure 1
      -- `l4 run` has the ceiling of a million for the lists of an answer
      -- together, whatever the setting says (a limit of 100 makes it 10,000
      -- for `l4 batch`), so it prints the cut table of 201 by 201 cells as it
      -- always did.
      forM_ [env, Nothing] \ e -> do
        Output _ rout _ <- runL4WithEnv e bin ["run", endlessFixture]
        rout `shouldSatisfy` ("..." `isInfixOf`)
        rout `shouldSatisfy` (not . ("elements together" `isInfixOf`))

  -- A value nests to 200 levels. The refusal in the innermost field of a
  -- tower of 199 or 200 constructors is reached; below that the answer is
  -- cut, `l4 run` prints it ending in "...", and `l4 batch` fails the row and
  -- names the nesting limit, where it used to hand on a null.
  describe "a value nested past the nesting limit" $ do
    it "is reached by l4 run and l4 batch down to the same level, and fails the row below it" $ do
      Output _ rout _ <- runL4 bin ["run", towerFixture]
      let blocks = drop 1 (T.splitOn "Evaluation[" (T.pack (filter (/= '\r') rout)))
          refuses b = "The model refuses to answer:" `T.isInfixOf` fst (T.breakOn "Trace:" (snd (T.breakOn "Result:" b)))
      map refuses blocks `shouldBe` [True, True, False]
      Output code bout _ <- runL4 bin ["batch", "-c", towerFixture, "-i", towerRows, "-e", "tower"]
      let rows = rowsOf bout
      map rowStatus rows `shouldBe` [Just (String "refused"), Just (String "refused"), Just (String "error")]
      case rowResult (rows !! 2) of
        Just (Object o) | Just (String e) <- KeyMap.lookup (Key.fromString "error") o -> do
          T.unpack e `shouldSatisfy` ("the nesting limit" `isInfixOf`)
          T.unpack e `shouldSatisfy` ("200 levels" `isInfixOf`)
        other -> expectationFailure ("expected an error row, got " <> take 300 (show other))
      code `shouldBe` ExitFailure 1

  -- The deep pin of EVAL AS OF SYSTEM TIME, EVAL UNDER VALID TIME, EVAL UNDER
  -- RULES EFFECTIVE AT and VALUE AT forces what it pins as far as the answer is
  -- read. If it stopped short, the elements past it would be worked out under
  -- the ambient date, and be the later rate, 9, with no sign of it. Each of
  -- the four directives is a list of 250 whose elements are 7 under the pin and
  -- 9 under the harness clock; the fourth has the two writes that its valid
  -- time reads in front of it, a 7 and a 9, which are not reads.
  describe "a list pinned to a date" $ do
    let pinnedUnder limit = do
          env <- withEnv ([("JL4_FIXED_NOW", "2025-01-31T15:45:30Z")] <> [("JL4_MAX_LIST_CELLS", v) | Just v <- [limit]])
          Output _ sout _ <- runL4WithEnv env bin ["run", pinnedFixture]
          pure (printedLists sout)
        reads' xs = filter (`elem` ["7", "9"]) xs

    -- `l4 run` shows 200 elements of the 250: the pin has to have snapshotted
    -- every one of them, and a 9 in the list would be one it left to the
    -- ambient date. (The valid-time list begins with its two writes, a 7 and
    -- a 9, which are not reads, so it holds one 9 and 199 sevens.)
    it "has every element l4 run shows from the pinned date, under each of the four forms" $ do
      lists <- pinnedUnder Nothing
      map length lists `shouldBe` replicate 4 201
      map (length . filter (== "9") . reads') lists `shouldBe` [0, 0, 0, 1]
      map (length . filter (== "7") . reads') lists `shouldBe` [200, 200, 200, 199]
      map last lists `shouldBe` replicate 4 "..."

    -- With the limit at 120 a list of 120 is read whole, and a list of 121 is
    -- not, and what reads the 121st fails and names the limit, where it used
    -- to leave the last element to the ambient date. If the pin stopped a cell
    -- short of what the evaluator reads, the last element of the 120 would be
    -- a 9 and not a 7.
    forM_ [("pinned by rule date", "rules' effective date"), ("pinned by system time", "system time")] \(entry, form) ->
      it ("has every element l4 batch reads from the pinned date, to the last cell of the limit, pinned by the " <> form) $ do
        env <- withEnv [("JL4_FIXED_NOW", "2025-01-31T15:45:30Z"), ("JL4_MAX_LIST_CELLS", "120")]
        Output _ sout _ <- runL4WithEnv env bin ["batch", "-c", pinnedFixture, "-i", pinnedRows, "-e", entry]
        let rows = rowsOf sout
        map rowStatus rows `shouldBe` [Just (String "success"), Just (String "error")]
        (listToMaybe rows >>= rowResult >>= numbersOf) `shouldBe` Just (replicate 120 (Number 7))
        case drop 1 rows of
          [row] | Just (Object o) <- rowResult row, Just (String e) <- KeyMap.lookup (Key.fromString "error") o -> do
            T.unpack e `shouldSatisfy` ("more than 120 elements" `isInfixOf`)
            T.unpack e `shouldSatisfy` ("JL4_MAX_LIST_CELLS" `isInfixOf`)
          other -> expectationFailure ("expected an error row naming the limit, got " <> take 300 (show other))

    -- EVAL UNDER RULES ENCODED AT sets an axis that no rule can read yet, so a
    -- list pinned by it has no 7 and 9 to tell the pin from the ambient date,
    -- and `l4 run` prints the same list with the pin or without it. What the
    -- pin decides is how far a rule may read the list: the first 120 cells
    -- answer, and a read of the 121st fails and names the limit. Without the
    -- pin on this form both rows answer.
    it "reads a list pinned by the rules' encoding date to the limit and fails, naming it, past the limit" $ do
      env <- withEnv [("JL4_FIXED_NOW", "2025-01-31T15:45:30Z"), ("JL4_MAX_LIST_CELLS", "120")]
      Output code sout _ <- runL4WithEnv env bin ["batch", "-c", pinnedFixture, "-i", pinnedRows, "-e", "sum pinned by encoding date"]
      let rows = rowsOf sout
      map rowStatus rows `shouldBe` [Just (String "success"), Just (String "error")]
      (listToMaybe rows >>= rowResult) `shouldBe` Just (Number 840)
      case drop 1 rows of
        [row] | Just (Object o) <- rowResult row, Just (String e) <- KeyMap.lookup (Key.fromString "error") o -> do
          T.unpack e `shouldSatisfy` ("pinned to a date" `isInfixOf`)
          T.unpack e `shouldSatisfy` ("first 120 elements" `isInfixOf`)
          T.unpack e `shouldSatisfy` ("JL4_MAX_LIST_CELLS" `isInfixOf`)
        other -> expectationFailure ("expected an error row naming the pin, got " <> take 300 (show other))
      code `shouldBe` ExitFailure 1

    -- A rule that reads only the start of a long pinned list answers, as it
    -- did on unstable: the pin does not fail where nothing reads past what it
    -- pinned. A read past the limit fails, naming it, and says that the list
    -- is pinned to a date.
    describe "read only at its start" $ do
      it "answers under l4 run for each of the three forms, at the default limit" $ do
        Output _ sout _ <- runL4 bin ["run", prefixFixture]
        let out = filter (/= '\r') sout
        T.count "LIST 1, 2, 3, 4, 5" (T.pack out) `shouldBe` 2
        T.count "\n  15\n" (T.pack out) `shouldBe` 1
        out `shouldSatisfy` (not . ("is pinned to its first" `isInfixOf`))

      it "answers up to the limit under l4 batch and fails, naming the limit, past it" $ do
        env <- withEnv [("JL4_MAX_LIST_CELLS", "100")]
        Output code sout _ <- runL4WithEnv env bin ["batch", "-c", prefixFixture, "-i", prefixRows, "-e", "sum of the first"]
        let rows = rowsOf sout
        map rowStatus rows `shouldBe` [Just (String "success"), Just (String "success"), Just (String "error")]
        map rowResult (take 2 rows) `shouldBe` [Just (Number 15), Just (Number 5050)]
        case drop 2 rows of
          [row] | Just (Object o) <- rowResult row, Just (String e) <- KeyMap.lookup (Key.fromString "error") o -> do
            T.unpack e `shouldSatisfy` ("pinned to a date" `isInfixOf`)
            T.unpack e `shouldSatisfy` ("first 100 elements" `isInfixOf`)
            T.unpack e `shouldSatisfy` ("JL4_MAX_LIST_CELLS" `isInfixOf`)
          other -> expectationFailure ("expected an error row naming the pin, got " <> take 300 (show other))
        code `shouldBe` ExitFailure 1
