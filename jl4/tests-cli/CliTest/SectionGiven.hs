-- | The verdicts of @l4 prove@ over the text of the fixtures that names its
-- inputs with a section GIVEN, and over the other files that the earlier
-- tests of @l4 prove@ read, as one table:
-- @fixtures\/section-given\/verdicts.tsv@.
--
-- A file has one line of the table for each of its @#ASSERT@s, and one line
-- @about@ that says what the file is there to check. An example runs
-- @l4 prove FILE --json@ once and compares the whole list of line, verdict and
-- reason with the table, in both directions. The words of a line are looked
-- for in what the answer says: the inputs of its counterexample, why it is
-- partial, why it says nothing, the detail, and how many points were tried,
-- in that order and joined by " | ".
--
-- A line marked @pending@ states what is right and is not so today: the
-- example is reported as pending while the program says otherwise, and fails
-- once the program says what the line states, so that the mark is taken out.
module CliTest.SectionGiven (spec, fixtures) where

import Control.Monad (forM, forM_, unless)
import Data.Aeson (Value)
import Data.List (intercalate, isInfixOf, isSuffixOf, mapAccumL, nub, sort)
import Data.Maybe (fromMaybe, mapMaybe)
import System.Directory (doesDirectoryExist, listDirectory)
import System.FilePath ((</>))
import Test.Hspec
import Test.Hspec.Core.Runner (Config (configConcurrentJobs))
import Test.Hspec.Core.Spec (modifyConfig)

import CliTest.Common
import CliTest.Report (arrayAt, decodeOrFail, field, intAt, objectStrings, stringAt)

tablePath :: FilePath
tablePath = fixtureDir </> "section-given" </> "verdicts.tsv"

fixtures :: [FilePath]
fixtures = [tablePath]

-- | A line of the table, or an answer of the program: the line of the
-- @#ASSERT@, the verdict, and the words that the answer must say.
type Claim = (Int, String, String)

-- | A file of the table: its path under 'fixtureDir', what it is there to
-- check, and its claims in the order of the table.
data File = File FilePath String [Claim]

readTable :: IO [File]
readTable = do
  table <- readUtf8 tablePath
  let rows = [ splitTabs l | l <- lines table, not (null l), take 1 l /= "#" ]
      names = nub [ f | f : _ <- rows ]
  forM names \name -> do
    let abouts = [ a | [f, "about", a] <- rows, f == name ]
        claims = [ (read l, v, r) | [f, l, v, r] <- rows, f == name ]
        read' = length [ () | f : _ <- rows, f == name ]
    case abouts of
      [a] | read' == 1 + length claims -> pure (File name a claims)
      _ -> fail ("verdicts.tsv: " <> name <> " needs one line \"about\" and lines of four columns")

splitTabs :: String -> [String]
splitTabs s = case break (== '\t') s of
  (cell, _ : rest) -> cell : splitTabs rest
  (cell, []) -> [cell]

render :: Claim -> String
render (l, v, r) = show l <> ": " <> v <> (if null r then "" else " [" <> r <> "]")

-- | The answer for one @#ASSERT@ of @l4 prove --json@, as a line to compare
-- with the line of the table that stands for it, where there is one.
answer :: Maybe (String, String) -> Value -> String
answer expected a = case expected of
  Just ("pending", right)
    | word == right -> show line' <> ": now says " <> right <> ", so take out the pending mark"
    | otherwise -> render (line', "pending", right)
  Just (_, words')
    | null words' -> render (line', word, "")
    | words' `isInfixOf` said -> render (line', word, words')
    | otherwise -> render (line', word, said)
  Nothing -> render (line', word, said)
 where
  line' = fromMaybe 0 (intAt "line" a)
  word = fromMaybe "" (stringAt "verdict" a) <> maybe "" (const ", says nothing") (stringAt "saysNothing" a)
  said = intercalate " | " (filter (not . null) (found : told <> [points]))
  found = intercalate ", " [ k <> " = " <> v | (k, v) <- sort (maybe [] objectStrings (field "counterexample" a)) ]
  told = mapMaybe (`stringAt` a) ["notCovered", "saysNothing", "detail"]
  points = maybe "" (\n -> "tried at " <> show n <> " points") (intAt "samplePointsChecked" a)

-- | The answers of a run beside the table's lines. A line number may stand for
-- more than one @#ASSERT@, which are taken in their order.
answers :: [Claim] -> [Value] -> [String]
answers claims = snd . mapAccumL step claims
 where
  step left a =
    let l = fromMaybe 0 (intAt "line" a)
     in case break (\(l', _, _) -> l' == l) left of
          (earlier, (_, v, r) : later) -> (earlier <> later, answer (Just (v, r)) a)
          (_, []) -> (left, answer Nothing a)

-- | Every @.l4@ file under a directory, as paths under 'fixtureDir'.
filesUnder :: FilePath -> IO [FilePath]
filesUnder dir = do
  names <- listDirectory (fixtureDir </> dir)
  fmap concat $ forM names \n -> do
    let p = dir <> "/" <> n
    isDir <- doesDirectoryExist (fixtureDir </> p)
    if isDir then filesUnder p else pure [ p | ".l4" `isSuffixOf` p ]

spec :: FilePath -> Spec
spec bin = describe "l4 prove over the text of the fixtures with a section GIVEN" $ do
  files <- runIO readTable

  it "has every file of section-given/ in its table of verdicts" $ do
    own <- filesUnder "section-given"
    let listed = [ f | File f _ _ <- files ]
    sort (filter (`notElem` listed) own) `shouldBe` []

  -- the examples spend their time in l4 and the solver, so some run side by
  -- side. hspec gives one job to each capability, of which this program has
  -- one; the setting reaches only examples marked parallel, as these are.
  modifyConfig \c -> c { configConcurrentJobs = Just 4 }
  parallel $ forM_ files \(File file about claims) ->
    it (about <> " (" <> file <> ")") $ withZ3 $ do
      Output _ sout serr <- runL4 bin ["prove", fixtureDir </> file, "--json", "--solver", "z3", "--timeout", "30"]
      report <- if null sout then fail ("l4 prove gave no report: " <> serr) else decodeOrFail sout
      -- an #ASSERT of a REFUSE is not asked about, and would have no answer here
      intAt "refusedAssertionsSkipped" report `shouldBe` Just 0
      answers claims (arrayAt "assertions" report) `shouldBe` map render claims
      let open = [ show l <> " should be " <> right | (l, "pending", right) <- claims ]
      unless (null open) $ pendingWith ("not so today: line " <> intercalate ", line " open)
