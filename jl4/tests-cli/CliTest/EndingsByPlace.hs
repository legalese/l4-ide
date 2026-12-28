-- | What becomes of a duty when the part of an @UNTIL@ or @EXPIRES@ ends, for each way a
-- part can end and each place a duty can stand in it (legalese/l4-ide#1481).
--
-- The fixtures in @tests-cli/fixtures/endings-by-place/@ hold one contract and one
-- @#TRACE@ for each cell of the table: nine ways to end (a last day fixed in the contract,
-- a notice, a count from a warning, an act with no last day, an act before, on and after
-- the last day, an act for cause, with the cause present and absent) and the places a duty
-- can stand (alone, each side of a @RAND@, each side of an @ROR@ with the other side due
-- before, on or after the day or not at all, in the remedy of a failure, after a failure,
-- as a ban or permission of its own, never triggered), and for four of the ways an @ROR@
-- of three sides. Above each @#TRACE@ a line says what the result and the norm log must be,
-- written from UNTIL-SPEC §6.1 before the build was looked at, and the line above it says
-- which sentence decides:
--
-- * @-- EXPECT@: the spec decides it, and the build must agree.
-- * @-- OPEN Qn@: the spec leaves the question open (UNTIL-SPEC §1.7, question n), and the
--   line is what the build answers today, so that a change to the answer is noticed.
-- * @-- PENDING #n@: the spec decides it and the build does not agree (legalese/l4-ide#n).
--   The line is what the spec says. The cell fails when the build starts to agree, so that
--   the mark is taken off in the change that mends the build, and when its result stops
--   being the spec's: a cell that is pending on the norm log does not excuse the result.
--   Where the result itself is not the spec's, the line carries @build-result=@ with what the
--   build answers today, and the cell fails when that changes. On such a cell the test reads
--   only the result: its other keys say what the spec gives and are not checked.
-- * @-- UNDECIDED@: nobody has given an answer, or the build is known to differ for a reason
--   that has its own issue; the cell is counted and not judged.
-- * @-- NOT JUDGED: aN@ is a comment, not a kind: it names a duty that a cell leaves out of its
--   answer, for a reason that has its own issue (legalese/l4-ide#1490).
--
-- A cell is judged on the results and on the norm log: the fate of each duty named in the
-- line (the last entry the log makes for it; @never-armed@ when it makes none), the result
-- (@FULFILLED@, @BREACH@, or @OPEN@ when an obligation is left), and whether the note
-- "Ended unfinished" is printed. A key that the spec does not decide is left out of the
-- line. Whatever the line says, every judged cell must also have the note name each duty
-- that the log calls dropped and no other (a ban or a permission is never named: UNTIL.md),
-- and the run must end without an error. The test does not read the day or the party of a
-- breach, or the time a duty failed: a key that names one is not checked. Every @#TRACE@ must carry one of the four lines
-- and have exactly one answer in the output, and no answer may be left without a @#TRACE@,
-- so a cell that is not read fails; the last test counts the cells and prints how many of
-- each kind there are.
module CliTest.EndingsByPlace (spec) where

import Control.Monad (unless)
import Data.Char (isSpace)
import Data.List (isInfixOf, isPrefixOf, isSuffixOf, nub, sort, stripPrefix)
import Data.Maybe (fromMaybe, listToMaybe, mapMaybe)
import System.Directory (listDirectory)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import Test.Hspec

import CliTest.Common

dir :: FilePath
dir = "tests-cli" </> "fixtures" </> "endings-by-place"

-- | What the files must hold: update these when a cell is added or one is decided.
expectedFiles, expectedJudged, expectedOpen, expectedPending, expectedUndecided :: Int
expectedFiles = 79
expectedJudged = 792
expectedOpen = 262
expectedPending = 255
expectedUndecided = 56

-- | What the source says about one @#TRACE@.
data Cell = MkCell
  { line    :: Int
  , wants   :: [(String, [String])]  -- ^ each key, and the words that will do
  , kind    :: Kind
  }

data Kind
  = Expect              -- ^ the spec decides, and the build agrees
  | Open String         -- ^ the spec leaves it open (the question's number); the build's answer today
  | Pending String      -- ^ the spec decides and the build does not agree (the issue)
  | Undecided           -- ^ counted, not judged
  | Unmarked            -- ^ no line at all
  deriving (Eq)

judged :: Cell -> Bool
judged c = c.kind == Expect || isOpenCell c

isPending :: Cell -> Bool
isPending c = case c.kind of { Pending _ -> True; _ -> False }

isOpenCell :: Cell -> Bool
isOpenCell c = case c.kind of { Open _ -> True; _ -> False }

-- | Each @#TRACE@ in the source, with the comment lines directly above it.
cellsOf :: String -> [Cell]
cellsOf src = [ cellAt n | (n, l) <- numbered, "#TRACE" `isPrefixOf` l ]
  where
    numbered = zip [1 :: Int ..] (lines src)
    above n = reverse (takeWhile ("--" `isPrefixOf`) (reverse [ l | (m, l) <- numbered, m < n ]))
    cellAt n =
      let cs = above n
          expect = mapMaybe (stripPrefix "-- EXPECT ") cs
          open = mapMaybe (stripPrefix "-- OPEN ") cs
          awaiting = mapMaybe (stripPrefix "-- PENDING ") cs
          undecided = [ () | c <- cs, "-- UNDECIDED" `isPrefixOf` c ]
          keys = map keyWords
          keyWords w = let (k, v) = break (== '=') w in (k, splitOn '|' (drop 1 v))
          labelled mk l = case words l of
            lab : ws -> MkCell n (keys ws) (mk lab)
            []       -> MkCell n [] Unmarked
      in case (open, awaiting, expect, undecided) of
        (o : _, _, _, _) -> labelled Open o
        (_, p : _, _, _) -> labelled Pending p
        (_, _, e : _, _) -> MkCell n (keys (words e)) Expect
        (_, _, _, _ : _) -> MkCell n [] Undecided
        _                -> MkCell n [] Unmarked

splitOn :: Char -> String -> [String]
splitOn c s = case break (== c) s of
  (a, _ : rest) -> a : splitOn c rest
  (a, [])       -> [a]

-- | What the output says for the @#TRACE@ on this line: its text.
blocksOf :: String -> [(Int, [String])]
blocksOf out = go (lines out)
  where
    go ls = case dropWhile (not . isHeader) ls of
      h : rest ->
        let (body, more) = break isHeader rest
        in (headerLine h, body) : go more
      [] -> []
    isHeader = ("Evaluation[" `isPrefixOf`)
    -- "Evaluation[3] @ path/file.l4:48:1-51:28": the line is the one before the span's column
    headerLine h = case reverse (splitOn ':' h) of
      _ : spanStart : l : _ | '-' `elem` spanStart -> fromMaybe (-1) (readInt l)
      _                                           -> -1
    readInt s = case reads s of { [(n, "")] -> Just n; _ -> Nothing }

-- | The result, the fates in the order the log gave them, and whether the note was printed.
data Got = MkGot { result :: String, fates :: [(String, String)], duties :: [String], named :: [String], namedBanOrPermission :: [String], ended :: Bool }

readBlock :: [String] -> Got
readBlock body = MkGot
  { result = case drop 1 (dropWhile (/= "Result:") body) of
      first : _ | trim first == "FULFILLED"                  -> "FULFILLED"
                | "DEONTIC BREACHED" `isPrefixOf` trim first -> "BREACH"
      _                                                      -> "OPEN"
  , fates = concat (mapMaybe fateOf body)
  , duties = [ a | l <- body, Just (a, m) <- [modalAct l], m `elem` ["MUST", "DO"] ]
  , named = [ trimEnd a | n <- notes, Just rest <- [stripAfter "Ended unfinished:" n], (m, a) <- pairs (words (beforeKept rest)), m `elem` ["MUST", "DO"] ]
  , namedBanOrPermission = [ trimEnd a | n <- notes, Just rest <- [stripAfter "Ended unfinished:" n], (m, a) <- pairs (words (beforeKept rest)), m `elem` ["MAY", "SHANT"] ]
  , ended = any ("Ended unfinished" `isInfixOf`) notes
  }
  where
    trimEnd = filter (`notElem` (",.;" :: String))
    -- the sentence about what is kept for an earlier failure follows the one about what is dropped
    beforeKept str = case [ take n str | n <- [0 .. length str], " Kept," `isPrefixOf` drop n str ] of
      t : _ -> t
      []    -> str
    pairs ws = zip ws (drop 1 ws)
    stripAfter pat str = case [ drop (length pat) t | t <- tailsOf str, pat `isPrefixOf` t ] of
      r : _ -> Just r
      []    -> Nothing
    tailsOf str = case str of { [] -> [[]]; _ : more -> str : tailsOf more }
    modalAct l = do
      rest <- stripPrefix "FATE " (trim l)
      let (_, modalAndAfter) = break (`elem` ["MUST", "MAY", "SHANT", "DO"]) (words rest)
      case modalAndAfter of
        m : rest' -> case dropWhile (== "NOT") rest' of
          act : _ -> Just (act, m)
          []      -> Nothing
        [] -> Nothing
    notes = takeWhile (not . null . trim) (drop 1 (dropWhile (/= "Notes:") body))
    trim = dropWhile isSpace . reverse . dropWhile isSpace . reverse
    -- an entry of the log, under the act, and under the act and its bearer (@a2\@Bob@)
    fateOf l = do
      rest <- stripPrefix "FATE " (trim l)
      let ws = words rest
          (fate, modalAndAfter) = break (`elem` ["MUST", "MAY", "SHANT", "DO"]) ws
          bearer = takeWhile (`notElem` (",]" :: String)) . drop 1 . dropWhile (/= '=') <$> listToMaybe [ w | w <- ws, "[bearer=" `isPrefixOf` w ]
      case modalAndAfter of
        _ : rest' -> case dropWhile (== "NOT") rest' of
          act : _ -> Just [ (a, fateWord (unwords fate)) | a <- act : [ act <> "@" <> b | Just b <- [bearer] ] ]
          []      -> Nothing
        [] -> Nothing
    fateWord = \ case
      "failed (to breach)" -> "failed(breach)"
      "failed (to LEST)"   -> "failed(LEST)"
      w                    -> map (\ c -> if c == ' ' then '-' else c) w

-- | The last entry the log makes for a duty, or @never-armed@.
fateOf' :: Got -> String -> String
fateOf' got act = case [ f | (a, f) <- got.fates, a == act ] of
  [] -> "never-armed"
  fs -> last fs

-- | The keys of a cell that the output does not bear out.
disagreements :: Cell -> Got -> [String]
disagreements cell got =
  [ k <> " should be " <> show ws <> " but is " <> have
  | (k, ws) <- cell.wants
  , let have = case k of
          "result" -> got.result
          "note"   -> if got.ended then "yes" else "no"
          act      -> fateOf' got act
  , have `notElem` ws
  ]

-- | The note names each duty that the log calls dropped, and no other.
naming :: Got -> [String]
naming got =
  [ act <> " is dropped, and the note does not name it" | act <- nub got.duties, fateOf' got act == "dropped", act `notElem` got.named ]
    <> [ act <> " is named in the note, and the log says " <> fateOf' got act | act <- nub got.named, fateOf' got act /= "dropped" ]
    <> [ act <> " is a ban or a permission, and the note names it" | act <- nub got.namedBanOrPermission ]

-- | What is wrong with a cell, whichever line it carries.
problemsOf :: Cell -> Got -> [String]
problemsOf cell got = disagreements cell got <> naming got

-- | A PENDING cell must still differ from the spec, and by what the line says. Where the line
-- carries @build-result=@, the result is what the build answers today and not the spec's.
pendingProblems :: Cell -> Got -> [String]
pendingProblems c got
  | not (null today) =
      [ "build-result= is no use on a cell whose line has no result=, or whose result= it repeats: the spec's result is " <> unwords specResult
      | null specResult || any (`elem` specResult) today ]
        <> [ "the build's result for this PENDING cell is " <> got.result <> ", and the line says build-result=" <> unwords today
               <> " (the spec says " <> unwords specResult <> "): if the build now gives the spec's result, take build-result off the line; otherwise change it"
           | got.result `notElem` today ]
  | not (null resultChanged) = ("the result of this PENDING cell is no longer the spec's: " <>) <$> resultChanged
  | otherwise = ["the build now agrees with the spec for this cell: change its PENDING line to EXPECT" | null wrong]
  where
    today = concat [ ws | ("build-result", ws) <- c.wants ]
    specResult = concat [ ws | ("result", ws) <- c.wants ]
    wrong = problemsOf (MkCell c.line [ w | w@(k, _) <- c.wants, k /= "build-result" ] c.kind) got
    resultChanged = [ d | d <- wrong, "result " `isPrefixOf` d ]

spec :: FilePath -> Spec
spec bin = describe "what becomes of a duty when a part ends, by ending and by place (legalese/l4-ide#1481)" $ do
  files <- runIO (sort . filter (".l4" `isSuffixOf`) <$> listDirectory dir)
  sources <- runIO (mapM (\ f -> (,) f <$> readUtf8 (dir </> f)) files)

  it "has the files the table is made of" $
    length files `shouldBe` expectedFiles

  mapM_ fileTest files

  it "judges every cell, and says how many" $ do
    let cells = concatMap (cellsOf . snd) sources
        nJudged = length (filter judged cells)
        nOpen = length (filter isOpenCell cells)
        nPending = length (filter isPending cells)
        nUndecided = length (filter (\ c -> c.kind == Undecided) cells)
    putStrLn $ "endings by place: " <> show nJudged <> " cells judged (" <> show nOpen
      <> " of them on a question that is open, so the answer is the build's), " <> show nPending
      <> " pending a repair (the build differs from the spec, checked to still differ), " <> show nUndecided
      <> " undecided and not judged, in " <> show (length files) <> " files"
    (nJudged, nOpen, nPending, nUndecided) `shouldBe` (expectedJudged, expectedOpen, expectedPending, expectedUndecided)
  where
    fileTest f = it ("judges each cell of " <> f) $ do
      src <- readUtf8 (dir </> f)
      Output code sout serr <- runL4 bin ["run", dir </> f]
      (code, if code == ExitSuccess then "" else take 600 (sout <> serr)) `shouldBe` (ExitSuccess, "")
      let cells = cellsOf src
          blocks = blocksOf sout
      unless (not (null cells)) $ expectationFailure "no #TRACE in the file"
      let unmarked = [ c.line | c <- cells, c.kind == Unmarked ]
      unmarked `shouldBe` []
      -- every evaluation in the output belongs to a #TRACE, and every #TRACE has one
      sort (map fst blocks) `shouldBe` sort (map (.line) cells)
      let problems =
            [ show c.line <> ": " <> d
            | c <- cells, judged c || isPending c
            , let found = lookup c.line blocks
            , d <- case found of
                Nothing   -> ["no answer in the output for this #TRACE\n" <> take 600 (sout <> serr)]
                Just body ->
                  let got = readBlock body
                  in if isPending c then pendingProblems c got else problemsOf c got
            ]
      problems `shouldBe` []
