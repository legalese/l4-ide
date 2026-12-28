{-# LANGUAGE OverloadedStrings #-}
-- | The label a follow-up carries in the norm log is the word the author wrote:
-- a follow-up written after @HENCE@ is armed by a @HENCE@, and one written after
-- @LEST@ by a @LEST@, whatever armed it (a performed act, a miss, a ban kept or
-- broken, an @UNTIL@ act, an @EXPIRES@ line, a notice, the join of an @EVERY@
-- group, a settled @ROR@, the next round of a rule that repeats). Reads such as
-- @OUTSTANDING (... UNDER LEST)@ find norms by that label, so a wrong label is a
-- wrong answer with no note (legalese/l4-ide#1479).
--
-- The fixtures are @examples/ok/norm-log/origin-label/*.l4@. Each section of one
-- is a construct, and the lines before a @#TRACE@ say what to expect of it:
--
-- > -- ORIGIN f1=HENCE g1=LEST f2=none BREACH=HENCE
-- > -- EXERCISED look1=yes
--
-- @ORIGIN@ gives, for each action, the word its follow-up was written with
-- (@none@: nothing may arm it; @BREACH@ stands for a bare @BREACH@). @EXERCISED@
-- says whether the directive's read let the permission of that name be exercised
-- (@yes@) or armed it and left it unexercised (@no@). Every @#TRACE@ in a
-- fixture needs one of them, and a line that does not parse fails, so a typo
-- cannot drop an expectation without a failure. This reads the golden that
-- @jl4-test@ has already compared with the real output, so a wrong golden, or a
-- re-blessed one, fails here; a changed output fails in the golden test beside
-- it. (Under the gate's slices the two run as separate processes, and this one
-- reads the goldens as they stand in the tree.)
--
-- To add a construct, append a section to the end of a fixture, write its
-- @ORIGIN@ line (and a read with an @EXERCISED@ line where the read's answer
-- matters), delete that fixture's @tests/*.golden@ files, and run @jl4-test@
-- twice: the first run writes the goldens and fails, and the second checks them.
-- Do not insert a section in the middle: every later @#TRACE@ moves, and the
-- goldens and this check are keyed by its line. A new fixture file needs a read
-- somewhere in it, because the norm log is written only for a module that has one.
module OriginLabel (originLabelTests) where

import Control.Monad (forM_)
import Data.Char (isDigit)
import Data.List (isInfixOf, isPrefixOf, sort, stripPrefix)
import System.Directory (doesFileExist, listDirectory)
import System.FilePath (takeExtension, (</>), (-<.>))
import Test.Hspec

-- | @examplesRoot@ is the @jl4/examples@ directory.
originLabelTests :: FilePath -> Spec
originLabelTests examplesRoot =
  describe "the label of a follow-up is the word the author wrote" $ do
    let dir = examplesRoot </> "ok" </> "norm-log" </> "origin-label"
    fixtures <- runIO (sort . filter ((== ".l4") . takeExtension) <$> listDirectory dir)
    it "has fixtures" $ fixtures `shouldSatisfy` (not . null)
    forM_ fixtures $ \name -> it name $ do
      src <- lines <$> readFile (dir </> name)
      let golden = dir </> "tests" </> (name -<.> "golden")
      present <- doesFileExist golden
      present `shouldBe` True
      out <- lines <$> readFile golden
      let expectations = expectationsOf src
          blocks = blocksOf out
          problems = concatMap (check blocks) expectations
      -- a positive control: a fixture that expects nothing, or a golden
      -- that holds no block, would pass the checks below for nothing
      length expectations `shouldSatisfy` (> 0)
      length blocks `shouldSatisfy` (>= length expectations)
      problems `shouldBe` []

-- | What the lines before a @#TRACE@ expect, with the line of the @#TRACE@, and the
-- marker lines that did not parse.
data Expected = Expected
  { traceLine :: Int
  , wants :: [Want]
  , unparsed :: [String]
  }

data Want
  = Origin String String   -- ^ an action, and the word its follow-up was written with, or @none@
  | Exercised String Bool  -- ^ a permission, and whether it was exercised
  deriving stock (Show)

expectationsOf :: [String] -> [Expected]
expectationsOf src =
  [ Expected n (concat ws) (concat bad)
  | (n, l) <- zip [1 ..] src
  , "#TRACE" `isPrefixOf` l
  , let (bad, ws) = unzip (map marker (comments n))
  ]
  where
    -- the comment lines just above line n
    comments n = reverse (takeWhile ("--" `isPrefixOf`) (reverse (take (n - 1) src)))
    marker l
      | Just rest <- stripPrefix "-- ORIGIN" l = tokens rest (\ a v -> a /= "" && v `elem` ["HENCE", "LEST", "none"]) Origin
      | Just rest <- stripPrefix "-- EXERCISED" l = tokens rest (\ a v -> a /= "" && v `elem` ["yes", "no"]) (\ a v -> Exercised a (v == "yes"))
      | otherwise = ([], [])
      where
        tokens rest ok mk = case rest of
          (c : _) | c /= ' ' -> ([l <> ": no space after the keyword"], [])
          _ | null (words rest) -> ([l <> ": nothing is expected"], [])
            | otherwise ->
                ( [ l <> ": cannot read " <> w | w <- words rest, not (good ok w) ]
                , [ mk a v | w <- words rest, Just (a, v) <- [split w], ok a v ] )
        good ok w = maybe False (uncurry ok) (split w)
        split w = case break (== '=') w of
          (a, '=' : v) -> Just (a, v)
          _ -> Nothing

-- | The norm log of each directive in a golden: the line the block starts at, and its rows.
blocksOf :: [String] -> [(Int, [String])]
blocksOf out = go (map header out `zip` out)
  where
    go ((Just n, _) : rest) = let (body, more) = span (isNothing' . fst) rest in (n, map snd body) : go more
    go (_ : rest) = go rest
    go [] = []
    isNothing' = maybe True (const False)
    -- "name.l4:LINE:COL-LINE:COL:" at the start of a line
    header l = case break (== ':') l of
      (f, ':' : r) | ".l4" `isInfixOf` f, (ds@(_ : _), ':' : _) <- span isDigit r -> Just (read ds :: Int)
      _ -> Nothing

check :: [(Int, [String])] -> Expected -> [String]
check blocks e = case lookup e.traceLine blocks of
  Nothing -> [ here <> "the golden has no block for this directive" ]
  Just rows -> noMarker <> map (here <>) e.unparsed <> concatMap (one rows) e.wants
  where
    noMarker = [ here <> "no ORIGIN or EXERCISED line above this #TRACE" | null e.wants, null e.unparsed ]
    one rows w = case w of
      Origin a "none" ->
        [ here <> a <> " must not be armed, and is" | any (\ (act, _) -> act == a) armedRows ]
        <> [ here <> "the block holds no armed row at all, so \"none\" proves nothing" | null armedRows ]
      Origin a word ->
        let labels = [ l | (act, Just l) <- armedRows, act == a ]
        in [ here <> a <> " was written after " <> word <> " and the log says "
               <> show (if null labels then ["no armed entry with a label"] else labels)
           | null labels || any (/= word) labels ]
      Exercised a yes ->
        let did = any (\ r -> ("FATE exercised MAY " <> a <> " ") `isInfixOf` r) rows
            armedMay = any (\ r -> ("FATE armed MAY " <> a <> " ") `isInfixOf` r) rows
        in [ here <> a <> " should have been exercised" | yes, not did ]
           <> [ here <> a <> " should not have been exercised" | not yes, did ]
           <> [ here <> a <> " was never armed, so \"no\" proves nothing" | not yes, not armedMay ]
      where armedRows = [ (act, labelOf r) | r <- rows, Just (_, act) <- [armed r] ]
    here = "line " <> show e.traceLine <> ": "

-- | An armed row: the modal and the action. @FATE armed MUST f1   [bearer=...]@.
-- A @FATE breached@ row (a bare @BREACH@) counts as an action named @BREACH@.
armed :: String -> Maybe (String, String)
armed r = case words (dropWhile (== ' ') r) of
  ("FATE" : "armed" : modal : action : _) -> Just (modal, filter (/= '`') action)
  ("FATE" : "breached" : _) -> Just ("", "BREACH")
  _ -> Nothing

-- | The word after @origin=@ in a row, if it has one.
labelOf :: String -> Maybe String
labelOf r = case breakOn "origin=" r of
  Just rest -> Just (takeWhile (`notElem` (" ," :: String)) rest)
  Nothing -> Nothing
  where
    breakOn pat s = case s of
      [] -> Nothing
      _ | pat `isPrefixOf` s -> Just (drop (length pat) s)
      (_ : t) -> breakOn pat t
