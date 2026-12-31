-- | Black-box tests for @l4 coverage@ over a DATE: the report of each fixture in
-- @fixtures/coverage-dates/@ and its exit status, and a differential test against
-- the evaluator (VERIFICATION-BACKEND-LOWERING-SPEC, the amendment of 2026-12-19
-- on @l4 coverage@ reading dates, under R-V7).
--
-- The silent risk of reading a date is a bucket reported __proved impossible__
-- that some date does realise: nothing but the solver says so, and a wrong
-- encoding of the calendar would say it without a word. The differential test
-- puts each of a few decisions of one DATE input and three or four conditions to
-- the evaluator at every date of a sample of years (the years around each leap
-- day and century that the conditions can tell apart, year 0 and the years
-- before it), and requires that
--
-- * no bucket reported proved impossible is realised by any of those dates,
-- * every bucket reported witnessed has, at each of its witnesses, exactly the
--   truth values of its own combination, as the evaluator reads them there, and
-- * every combination some date realises is a bucket reported witnessed.
--
-- The sample is what keeps this to a few seconds for each decision; the same
-- decisions were also run over every date from 0001-01-01 to 2100-12-31 and
-- the years -4 to 0 (see the specification).
module CliTest.CoverageDates (spec, fixtures, arrayAt, boolsAt, expectReport, statusOf) where

import Control.Monad (unless)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KM
import qualified Data.ByteString.Lazy.Char8 as BSL8
import Data.Bits (testBit, (.|.))
import Data.Char (isSpace)
import Data.Foldable (toList)
import Data.List (isInfixOf, isPrefixOf, isSuffixOf)
import qualified Data.Text as T
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

import CliTest.Common
import CliTest.Coverage (scrubSolverVersion)

-- | The files these tests read, checked before hspec runs anything.
fixtures :: [FilePath]
fixtures =
  [ dir </> f
  | f <- [ "ladder.l4", "year-ladder.l4", "record.l4", "unread.l4", "built-date.l4", "two-dates.l4", "three-dates.l4", "refuse.l4", "refused.l4", "own-order.l4", "own-order-forms.l4", "own-order-unrelated.l4", "own-local-order.l4", "own-local-equality.l4", "own-local-operators.l4", "own-local-floor.l4", "own-local-structure.l4", "own-local-no-date.l4", "own-local-no-date-all.l4", "own-local-date-all.l4", "own-top-level-calls.l4", "rungs-own-connectives.l4", "rungs-own-connectives-let.l4", "branch-complements.l4", "inert-text-context.l4", "prelude-ladder.l4", "lazy-field-date.l4", "record-literal-date.l4"
         , "expected/ladder.txt", "expected/year-ladder.txt", "expected/record.txt", "expected/built-date.txt"
         , "expected/two-dates.txt", "expected/three-dates.txt", "expected/refuse.txt", "expected/refused.txt"
         , "expected/own-order.txt", "expected/own-order-forms.txt", "expected/own-order-unrelated.txt", "expected/own-local-order.txt", "expected/own-local-equality.txt", "expected/own-local-operators.txt", "expected/own-local-floor.txt", "expected/own-local-structure.txt", "expected/own-local-no-date.txt", "expected/own-local-no-date-all.txt", "expected/own-local-date-all.txt", "expected/own-top-level-calls.txt", "expected/rungs-own-connectives.txt", "expected/rungs-own-connectives-let.txt", "expected/branch-complements.txt", "expected/inert-text-context.txt", "expected/prelude-ladder.txt", "expected/lazy-field-date.txt", "expected/record-literal-date.txt" ] ]

dir :: FilePath
dir = "tests-cli/fixtures/coverage-dates"

spec :: FilePath -> Spec
spec bin = describe "l4 coverage, over a DATE" $ do
  describe "the report" $ do
    -- The status is part of the claim, so it is asserted, not assumed. Each report is that of the decisions the command asks for (every
    -- decision of the file, but for `refuse.l4`, `own-order.l4`, `own-order-forms.l4` and `own-order-unrelated.l4`, whose overloads
    -- `__GEQ__` and the others are decisions of the file and are left out, and for `own-local-floor.l4`, which leaves out the rule `four` that its divisor names), and the file's comment says what it shows. A date is read, so a decision over one is covered at leaf level (exit 0)
    -- unless the report says otherwise below.
    it "covers a ladder over a date and a period written as two comparisons, with a witness at each boundary" $ withZ3 $
      expectReport bin ExitSuccess ["coverage", "--all", dir </> "ladder.l4"] (dir </> "expected/ladder.txt")
    it "covers a ladder over the year of a date, and the leap day of 1900 and of 2000" $ withZ3 $
      expectReport bin ExitSuccess ["coverage", "--all", dir </> "year-ladder.l4"] (dir </> "expected/year-ladder.txt")
    it "covers a date held by a record, two deep, and by the options of a choice" $ withZ3 $
      expectReport bin ExitSuccess ["coverage", "--all", dir </> "record.l4"] (dir </> "expected/record.txt")
    it "covers a decision with a date input that no condition reads, and gives the input a date in the witnesses" $ do
      Output code sout _ <- runL4 bin ["coverage", "--all", dir </> "unread.l4"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("d = DATE_FROM_DMY OF " `isInfixOf`)
    it "does not witness a combination at an input where a date built from a number raises" $ withZ3 $
      expectReport bin (ExitFailure 3) ["coverage", "--all", dir </> "built-date.l4"] (dir </> "expected/built-date.txt")
    -- A record built with a field that may raise is read by the solver as raising whole, so a bucket it rules out is asked again
    -- without definedness (main's #938, carried by the sync of 2026-12-19). Both scripts must state that every date the solver
    -- may choose is a real one ('wellFormed'), or a bucket that no date realises (a month past 12) is not reported impossible.
    it "calls a bucket impossible, and finds a witness, through the solver's second ask without definedness, where a date is held" $ withZ3 $
      expectReport bin ExitSuccess ["coverage", "--all", "--decision", "rule", dir </> "lazy-field-date.l4"] (dir </> "expected/lazy-field-date.txt")
    -- A date written out whole is defined, so a record that holds one is not a record built with a field that may raise, and a bucket
    -- the script with definedness rules out is proved impossible, not asked a second time and left undecided (found by reading the
    -- merge of this branch with main's #938, 2026-12-20).
    it "proves a bucket impossible where a record holds a date written out, and does not leave it undecided for a field that cannot raise" $ withZ3 $
      expectReport bin (ExitFailure 3) ["coverage", "--all", "--decision", "pays", dir </> "record-literal-date.l4"] (dir </> "expected/record-literal-date.txt")
    it "covers a decision of two date inputs" $ withZ3 $
      expectReport bin ExitSuccess ["coverage", "--all", dir </> "two-dates.l4"] (dir </> "expected/two-dates.txt")
    it "covers a decision of three date inputs, whose candidates make more combinations than the 4,096 points a decision is tried at" $ withZ3 $
      expectReport bin ExitSuccess ["coverage", "--all", dir </> "three-dates.l4"] (dir </> "expected/three-dates.txt")
    it "refuses what it does not read of dates: the clock, text, TIME and DATETIME, the date the rules take effect, and the library's YMD" $
      expectReport bin (ExitFailure 3) ["coverage", "--all", dir </> "refused.l4"] (dir </> "expected/refused.txt")
    -- Where a file defines its own order of dates as a top-level definition of two parameters, the leaf of a ladder (`d AT LEAST e`) is the call of that
    -- definition and is lowered by its body, and is not the calendar's. The four decisions each use one of `__GEQ__`, `__LEQ__`,
    -- `__LT__` and `__GT__` of the file, which compare the years alone: at 1 January and 1 June 2000 each differs
    -- from the calendar's order (checked 2026-12-19 with `l4 run` against the built-in day numbers), and so a combination of their conditions that the
    -- calendar makes impossible is realised, and the one that the file's order makes impossible (equal years and the order false, or equal years and the
    -- order true for `LESS THAN` and `GREATER THAN`) is reported so (checked by hand against the four definitions 2026-12-20; decided by Claude 2026-12-20,
    -- pending Meng's review). Each decision is covered at leaf level, exit status 0.
    it "reads the order of two dates by the file's own order, where the file defines one, for each of four operators" $ withZ3 $
      expectReport bin ExitSuccess
        [ "coverage", "--all"
        , "--decision", "in a year no earlier, but an earlier month", "--decision", "in a year no later, but a later month"
        , "--decision", "not in an earlier year, but an earlier month", "--decision", "not in a later year, but a later month"
        , dir </> "own-order.l4" ]
        (dir </> "expected/own-order.txt")
    -- The same where the order is defined in a form other than a top-level definition of two parameters: a local of a WHERE,
    -- a function that a LET binds, a top-level definition of no parameters whose value is a function, a function that a WHERE
    -- binds (one for each operator; each differs from the calendar's order at 1 January and 1 June 2000, checked 2026-12-19
    -- with `l4 run`). The leaf is refused, and the conditions as written are not covered either, because a local function or
    -- a function value is refused by name, so each decision is not covered, and the report names why.
    it "does not read the calendar's order of two dates where the file defines an order of its own as a local, a lambda or a function value" $
      expectReport bin (ExitFailure 3)
        [ "coverage", "--all"
        , "--decision", "at least, a local of a WHERE", "--decision", "at most, a function that a LET binds"
        , "--decision", "before, a top-level function value", "--decision", "after, a function that a WHERE binds"
        , dir </> "own-order-forms.l4" ]
        (dir </> "expected/own-order-forms.txt")
    -- The same for a leaf that compares two dates by their day numbers (`DATE_SERIAL d AT LEAST DATE_SERIAL e`, `Day d AT LEAST Day e`) and for
    -- EQUALS, which the ladder diagram also reads back as the operator only where the call is of the built-in: a local order of numbers, and a local equality of dates or of numbers, are not
    -- read as the calendar's (the six decisions of the two fixtures each differ from the calendar's reading, the three of the order at 1 January 2000 and 1 January 2001 and
    -- the three of the equality at 1 January and 1 June 2000, checked 2026-12-19 with `l4 run`; decided by Claude 2026-12-19, pending Meng's review).
    it "does not read the order of two day numbers as the calendar's where the file defines a local order of numbers" $
      expectReport bin (ExitFailure 3) ["coverage", "--all", dir </> "own-local-order.l4"] (dir </> "expected/own-local-order.txt")
    it "does not read the equality of two dates as the calendar's where the file defines a local equality, of dates or of numbers" $
      expectReport bin (ExitFailure 3) ["coverage", "--all", dir </> "own-local-equality.l4"] (dir </> "expected/own-local-equality.txt")
    -- And for the other operators that are read back as the operator where the call is of the built-in, where the definition is a local and a date is read: a local `__PLUS__` over
    -- numbers, and a local `__AND__` and `__NOT__` (the three decisions each differ from the built-in reading under `l4 run`, checked 2026-12-19).
    it "does not read the built-in sum, conjunction and negation where the file defines a local one, in a decision that reads a date" $
      expectReport bin (ExitFailure 3) ["coverage", "--all", dir </> "own-local-operators.l4"] (dir </> "expected/own-local-operators.txt")
    -- And for the one place that matches a quotient itself and lowers its sides itself: the quotient inside FLOOR, by a whole number or by a
    -- name for one, which is written in the integers where a date is read (the three decisions each differ from the built-in reading at 1 January of
    -- year 125, checked 2026-12-19 with `l4 run`; decided by Claude 2026-12-19, pending Meng's review).
    it "does not read the quotient inside FLOOR as the built-in where the file defines a local quotient, in a decision that reads a date" $
      expectReport bin (ExitFailure 3) ["coverage", "--all", "--decision", "a local quotient in a floor", "--decision", "a let quotient in a floor", "--decision", "a local quotient by a name in a floor", dir </> "own-local-floor.l4"] (dir </> "expected/own-local-floor.txt")
    -- The same where no date is read (legalese/l4-ide#1133): a local definition of an operator's name is the call of that definition, not the
    -- built-in's node, whether or not the decision reads a date (the four decisions each differ from the built-in reading under `l4 run`, checked
    -- 2026-12-20; decided by Claude 2026-12-20, pending Meng's review).
    it "does not read a call of a local operator as the built-in, in a decision that reads no date, and refuses the local definition by name" $
      expectReport bin (ExitFailure 3) ["coverage", "--all", dir </> "own-local-no-date.l4"] (dir </> "expected/own-local-no-date.txt")
    -- A file's own top-level definition of an operator's name, called from a leaf, is lowered as the call of that definition (the diagram does not read it back as the
    -- built-in's node): the file's own order of dates, its own `__CONS__` over numbers and its own `__NOT__` over dates, each in a decision that reads a date; the report
    -- is at leaf level, and each bucket claimed impossible follows from the definition (checked by hand 2026-12-20; decided by Claude 2026-12-20, pending Meng's review).
    it "covers a decision at leaf level where it calls the file's own top-level order of dates, CONS and NOT, by the definitions of the file" $ withZ3 $
      expectReport bin ExitSuccess ["coverage", "--all", dir </> "own-top-level-calls.l4"] (dir </> "expected/own-top-level-calls.txt")
    -- A text that is a direct operand of an AND or an OR is an inert element in the context the checker gave it, which the evaluator reads (an OR's is FALSE): the
    -- diagram's read-back by identity keeps it, where it had given a text under a NOT, an IMPLIES or as an IF condition, also inside a call, no context (TRUE), and the report called a
    -- combination impossible that the rule realises (a review of the read-back by identity; decided by Claude 2026-12-20, pending Meng's review).
    it "keeps the context the checker gave a text in a leaf: in a call of the file's own OR, as an IF condition, under a NOT as the argument of a call" $ withZ3 $
      expectReport bin ExitSuccess ["coverage", "--all", dir </> "inert-text-context.l4"] (dir </> "expected/inert-text-context.txt")
    -- `L4.Coverage.Rungs` still splits a decision's body by the SPELLING of `__AND__` and `__NOT__`. The six forms in which a file's own definition of them can reach that
    -- split (locals of a WHERE and lambdas of a LET, each with and without a date; top-level over a DATE; top-level over a record) are each refused, and none is covered
    -- with a claim (checked 2026-12-20; decided by Claude 2026-12-20, pending Meng's review).
    it "refuses a decision that calls a file's own __AND__ and __NOT__, in each of the four forms here (the two LET forms are the next test) that reach the split of the rungs by spelling" $ withZ3 $
      expectReport bin (ExitFailure 3) ["coverage", "--all", dir </> "rungs-own-connectives.l4"] (dir </> "expected/rungs-own-connectives.txt")
    -- Forms 2 and 4 of the six, a LET-bound `__AND__` and `__NOT__`, are in a file of their own: a LET over the name of a rule of the same file is refused by the checker
    -- (legalese/l4-ide#1587), and in the file above the top-level `__AND__` and `__NOT__` are rules of that file (decided by Claude 2026-12-30, pending Meng's review).
    it "refuses a decision whose `__AND__` and `__NOT__` are lambdas that a LET binds, by name" $ withZ3 $
      expectReport bin (ExitFailure 3) ["coverage", "--all", dir </> "rungs-own-connectives-let.l4"] (dir </> "expected/rungs-own-connectives-let.txt")
    -- A BRANCH whose first two guards are `d LESS THAN e` and `d AT LEAST e` over two dates (the library's overloads, calls, not the built-in's nodes): the diagram does not
    -- take them for complements, which it does for numbers, and the report is the one it was (the same two decisions, in a file that imports daydate).
    it "reports a BRANCH over the complementary guards of two dates and of two numbers alike, the same as the earlier build did" $ withZ3 $
      expectReport bin ExitSuccess ["coverage", "--all", dir </> "branch-complements.l4"] (dir </> "expected/branch-complements.txt")
    -- The 15 names that the diagram can read a call back as, one decision each that defines a local of the name and uses it: without a date
    -- (legalese/l4-ide#1133) and with one. The tables are generated (the header of each fixture says so) and the refusal is by the name of the local definition.
    it "refuses by name the local definition of each of the 15 operator names that a decision calls, where it reads no date" $
      expectReport bin (ExitFailure 3) ["coverage", "--all", dir </> "own-local-no-date-all.l4"] (dir </> "expected/own-local-no-date-all.txt")
    it "refuses by name the local definition of each of the 15 operator names that a decision calls, where it reads a date" $ withZ3 $
      expectReport bin (ExitFailure 3) ["coverage", "--all", dir </> "own-local-date-all.l4"] (dir </> "expected/own-local-date-all.txt")
    -- A NOT that is the call of a local `__NOT__` is not the built-in's NOT: the ladder diagram reads an operator back by the definition the checker
    -- resolved, so this call is drawn as a call, and a local definition that takes a parameter is refused by name (decided by Claude 2026-12-20,
    -- pending Meng's review).
    it "does not read a call of a local NOT as the built-in's NOT, and refuses the local definition by name" $
      expectReport bin (ExitFailure 3) ["coverage", "--all", dir </> "own-local-structure.l4"] (dir </> "expected/own-local-structure.txt")
    -- A definition of that name over something that cannot be a date, a record here, is not an order of dates, and the checker cannot have chosen
    -- it for two of them, so the leaf is read as the calendar's.
    it "reads the order of two dates as the calendar's where the file defines an order of its own for something that is not a date, as a top-level rule" $ withZ3 $
      expectReport bin ExitSuccess ["coverage", "--all", "--decision", "not before", dir </> "own-order-unrelated.l4"] (dir </> "expected/own-order-unrelated.txt")
    -- The prelude defines the four operators of order over MAYBE NUMBER and `__EQUALS__` over SET OF a (and `time` and `datetime` the orders over TIME
    -- and DATETIME), and 52 of the 61 files under jl4/examples that write `IS A DATE` import it: a file that imports it and daydate must be read at
    -- leaf level, or dates would be out of `l4 coverage` for most files. This is that case, a ladder of dates and an equality of two dates (decided
    -- by Claude 2026-12-19, pending Meng's review).
    it "reads a date ladder and an equality of dates at leaf level in a file that imports the prelude and daydate" $ withZ3 $
      expectReport bin ExitSuccess ["coverage", "--all", dir </> "prelude-ladder.l4"] (dir </> "expected/prelude-ladder.txt")
    it "does not cover a decision that reaches a REFUSE of a date, and covers the one beside it that does not" $
      expectReport bin (ExitFailure 3)
        [ "coverage", "--all", "--decision", "late by the date to use", "--decision", "late by no date at all"
        , "--decision", "late and not refused", dir </> "refuse.l4" ]
        (dir </> "expected/refuse.txt")

  describe "against the evaluator" $ do
    -- Cost, measured 2026-12-19 on nye with z3 4.16.0 at a load of about 40: 46 to 49 s for the 10 examples of `l4 coverage,
    -- over a DATE` as that group then was, most of it these 13 cases, each with its coverage run and its folds of the evaluator.
    it "reports no bucket proved impossible that a date realises, and each witness realises its own bucket" $ withZ3 $
      withSystemTempDirectory "l4-coverage-dates" \tmp ->
        mapM_ (checkCase bin tmp) cases

----------------------------------------------------------------------------
-- The decisions
----------------------------------------------------------------------------

-- | A decision of the one input @d@, whose conditions are these, one to a line.
data Case = Case { caseName :: String, caseLeaves :: [String], caseBranch :: Bool }

cases :: [Case]
cases =
  [ Case "leap day 1900" [feb29a, feb29b, "DATE_YEAR d EQUALS 1900"] False
  , Case "leap day 2000" [feb29a, feb29b, "DATE_YEAR d EQUALS 2000"] False
  -- no candidate is a 29 February 1600, so only the solver can find (or fail to find) the one date of that bucket
  , Case "leap day 1600" [feb29a, feb29b, "DATE_YEAR d EQUALS 1600"] False
  , Case "leap day -4" [feb29a, feb29b, "DATE_YEAR d EQUALS 0 MINUS 4"] False
  , Case "leap day -1" [feb29a, feb29b, "DATE_YEAR d EQUALS 0 MINUS 1"] False
  , Case "leap day year 0" [feb29a, feb29b, "DATE_YEAR d EQUALS 0"] False
  , Case "leap rule" ["DATE_YEAR d MODULO 4 EQUALS 0", "DATE_YEAR d MODULO 100 EQUALS 0", "DATE_YEAR d MODULO 400 EQUALS 0", feb29b] False
  , Case "century" ["FLOOR (DATE_YEAR d DIVIDED BY 100) EQUALS 19", "DATE_YEAR d LESS THAN 1900", "DATE_YEAR d MODULO 100 EQUALS 0", "DATE_YEAR d EQUALS 1900"] False
  , Case "negative years" ["DATE_YEAR d LESS THAN 0", "DATE_YEAR d EQUALS 0", "DATE_YEAR d MODULO 4 EQUALS 0", feb29b] False
  , Case "the order of two dates" ["d AT LEAST DATE_FROM_DMY 1 3 1900", "d AT MOST DATE_FROM_DMY 29 2 2000", feb29a] False
  , Case "the equality of two dates" ["d EQUALS DATE_FROM_DMY 29 2 2000", "d AT LEAST DATE_FROM_DMY 1 3 1900", "d AT MOST DATE_FROM_DMY 29 2 2000"] False
  , Case "days of the month" ["DATE_DAY d EQUALS 31", feb29b, "DATE_DAY d AT LEAST 29", "DATE_DAY d EQUALS 30"] False
  , Case "leap day 1900, as a BRANCH" [feb29a, feb29b, "DATE_YEAR d EQUALS 1900"] True
  ]
 where
  feb29a = "DATE_DAY d EQUALS 29"
  feb29b = "DATE_MONTH d EQUALS 2"

-- | The decision, and the line of each condition in it.
decisionText :: Case -> (String, [Int])
decisionText c = (unlines ls, lineOf)
 where
  header = ["IMPORT daydate", "", "GIVEN d IS A DATE", "GIVETH A " <> (if c.caseBranch then "NUMBER" else "BOOLEAN"), "`" <> c.caseName <> "` d MEANS"]
  body
    | c.caseBranch = ["  BRANCH"] <> [ "    IF " <> t <> " THEN " <> show i | (i, t) <- zip [1 :: Int ..] c.caseLeaves ] <> ["    OTHERWISE 0"]
    | otherwise = [ (if i == 0 then "  " else "  AND ") <> t | (i, t) <- zip [0 :: Int ..] c.caseLeaves ]
  ls = header <> body
  lineOf = [ length header + (if c.caseBranch then 1 else 0) + i | i <- [1 .. length c.caseLeaves] ]

-- | The evaluator's side: the same conditions, as the bits of one number, folded over every date of the years that are
-- swept (a bit set of the vectors seen), and the same number at each witness.
oracleText :: Case -> [(Integer, Integer, Integer)] -> String
oracleText c witnesses = unlines $
  [ "IMPORT prelude", "IMPORT daydate", ""
  , "GIVEN d IS A DATE", "GIVETH A NUMBER", "`mask` d MEANS" ]
  <> [ (if i == 0 then "  " else "  PLUS ") <> show (2 ^ i :: Int) <> " TIMES (IF " <> t <> " THEN 1 ELSE 0)" | (i, t) <- zip [0 :: Int ..] c.caseLeaves ]
  <>
  [ ""
  , "GIVEN acc IS A NUMBER"
  , "      k IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`add mask` acc k MEANS"
  , "  IF (FLOOR (acc DIVIDED BY EXPONENT 2 k)) MODULO 2 EQUALS 1 THEN acc ELSE acc PLUS EXPONENT 2 k"
  , ""
  , "GIVEN y IS A NUMBER"
  , "      m IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`days in month` y m MEANS"
  , "  IF m EQUALS 2"
  , "  THEN IF (y MODULO 4 EQUALS 0 AND y MODULO 100 GREATER THAN 0) OR y MODULO 400 EQUALS 0 THEN 29 ELSE 28"
  , "  ELSE IF m EQUALS 4 OR m EQUALS 6 OR m EQUALS 9 OR m EQUALS 11 THEN 30 ELSE 31"
  , ""
  , "GIVEN acc IS A NUMBER"
  , "      y IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`year sweep` acc y MEANS"
  , "  foldl (GIVEN acc2, m YIELD"
  , "           foldl (GIVEN acc3, dd YIELD `add mask` acc3 (`mask` (DATE_FROM_DMY dd m y))) acc2 (range 1 (`days in month` y m)))"
  , "        acc (range 1 12)"
  , "" ]
  <> [ "#EVAL foldl `year sweep` 0 (range " <> number lo <> " " <> number hi <> ")" | (lo, hi) <- sweptYears ]
  <> [ "#EVAL `mask` (DATE_FROM_DMY " <> unwords (map number [d, m, y]) <> ")" | (d, m, y) <- witnesses ]
 where
  number n
    | n < 0 = "(0 MINUS " <> show (negate n) <> ")"
    | otherwise = show n

-- | The years put to the evaluator: year 0 and the years before it that matter, the years about the leap days and
-- centuries the conditions tell apart, and a few others.
sweptYears :: [(Integer, Integer)]
sweptYears = [(-4, 4), (1596, 1604), (1896, 1904), (1996, 2004), (2010, 2015), (2022, 2026), (2096, 2100)]

----------------------------------------------------------------------------
-- The check
----------------------------------------------------------------------------

checkCase :: FilePath -> FilePath -> Case -> IO ()
checkCase bin tmp c = do
  let (text, leafLines) = decisionText c
      decisionFile = tmp </> (map safe c.caseName <> ".l4")
      oracleFile = tmp </> (map safe c.caseName <> "-oracle.l4")
      n = length c.caseLeaves
  writeFile decisionFile text
  Output code sout serr <- runL4 bin ["coverage", "--all", "--json", decisionFile]
  let why = c.caseName <> ": " <> show code <> "\n" <> serr
  report <- case Aeson.decode (BSL8.pack sout) of
    Just v -> pure v
    Nothing -> expectationFailure ("no coverage report for " <> why) >> fail "no report"
  decision <- case [ d | Aeson.Object o <- arrayAt "decisions" report, Just (Aeson.String nm) <- [KM.lookup "name" o], T.unpack nm == c.caseName, d <- [o] ] of
    [d] -> pure d
    _ -> expectationFailure ("no decision " <> c.caseName <> " in its report") >> fail "no decision"
  -- the cover points are the conditions, in order: each is on the line its condition was written on
  let points = arrayAt "coverPoints" (Aeson.Object decision)
      pointLines = [ lineOfRange (T.unpack r) | Aeson.Object p <- points, Just (Aeson.String r) <- [KM.lookup "range" p] ]
  (c.caseName, pointLines, KM.lookup "level" decision) `shouldBe` (c.caseName, leafLines, Just (Aeson.String "leaf"))
  let buckets =
        [ (sum [ 2 ^ i | (i, True) <- zip [0 :: Int ..] (boolsAt "assignment" b) ], statusOf b, witnessesOf b)
        | Aeson.Object b <- arrayAt "buckets" (Aeson.Object decision) ]
      witnesses = concat [ ws | (_, "witnessed", ws) <- buckets ]
  (c.caseName, length buckets) `shouldBe` (c.caseName, 2 ^ n)
  writeFile oracleFile (oracleText c witnesses)
  Output _ sout' serr' <- runL4 bin ["run", oracleFile]
  let results = [ read (trim r) :: Integer | (a, r) <- zip (lines (sout' <> serr')) (drop 1 (lines (sout' <> serr'))), trim a == "Result:" ]
  (c.caseName, length results) `shouldBe` (c.caseName, length sweptYears + length witnesses)
  let realisedBits = foldr (.|.) 0 (take (length sweptYears) results)
      realised = [ k | k <- [0 .. 2 ^ n - 1], testBit realisedBits k ]
  -- no bucket reported proved impossible is one that a date realises
  (c.caseName, [ k | (k, s, _) <- buckets, s == "proved impossible", k `elem` realised ]) `shouldBe` (c.caseName, [] :: [Int])
  -- and every bucket is witnessed or proved impossible
  (c.caseName, [ (k, s) | (k, s, _) <- buckets, s `notElem` ["witnessed", "proved impossible"] ]) `shouldBe` (c.caseName, [])
  -- every combination that a date realises is a bucket reported witnessed
  (c.caseName, [ k | k <- realised, not (any (\(k', s, _) -> k' == k && s == "witnessed") buckets) ]) `shouldBe` (c.caseName, [])
  -- at each witness, the evaluator reads the conditions as the combination of the bucket says
  let atWitnesses = drop (length sweptYears) results
      expectedAtWitnesses = concat [ replicate (length ws) (toInteger k) | (k, "witnessed", ws) <- buckets ]
  (c.caseName, atWitnesses) `shouldBe` (c.caseName, expectedAtWitnesses)
 where
  safe ch = if ch `elem` (" -," :: String) then '_' else ch
  trim = reverse . dropWhile isSpace . reverse . dropWhile isSpace
  lineOfRange r = case break (== ':') r of
    (_, ':' : rest) -> read (takeWhile (/= ':') rest)
    _ -> -1 :: Int

arrayAt :: String -> Aeson.Value -> [Aeson.Value]
arrayAt k = \case
  Aeson.Object o | Just (Aeson.Array xs) <- KM.lookup (Key.fromString k) o -> toList xs
  _ -> []

boolsAt :: String -> KM.KeyMap Aeson.Value -> [Bool]
boolsAt k o = [ b | Aeson.Bool b <- arrayAt k (Aeson.Object o) ]

statusOf :: KM.KeyMap Aeson.Value -> String
statusOf b = case KM.lookup "status" b of
  Just (Aeson.String s) -> T.unpack s
  _ -> "?"

-- | The dates a bucket is witnessed at, as @DATE_FROM_DMY OF d, m, y@.
witnessesOf :: KM.KeyMap Aeson.Value -> [(Integer, Integer, Integer)]
witnessesOf b =
  [ date
  | Aeson.Object w <- arrayAt "witnesses" (Aeson.Object b)
  , Just (Aeson.Object ins) <- [KM.lookup "inputs" w]
  , Just (Aeson.String t) <- [KM.lookup "d" ins]
  , Just date <- [readDate (T.unpack t)] ]
 where
  readDate t
    | Just rest <- stripPrefix' "DATE_FROM_DMY OF " t
    , [d, m, y] <- splitOn ", " rest = Just (read d, read m, read y)
    | otherwise = Nothing
  stripPrefix' p s = if p `isPrefixOf` s then Just (drop (length p) s) else Nothing
  splitOn sep s = case breakOn sep s of
    (a, Nothing) -> [a]
    (a, Just r) -> a : splitOn sep r
  breakOn sep s = go "" s
   where
    go acc [] = (reverse acc, Nothing)
    go acc r@(ch : rest)
      | sep `isPrefixOf` r = (reverse acc, Just (drop (length sep) r))
      | otherwise = go (ch : acc) rest

-- | The report of a run against its golden, with the solver's version and the witnesses that the solver found taken out
-- of both: the first depends on the machine, and the second on the version of the solver (a model is any model: the
-- statuses, the counts and the candidates' witnesses do not).
expectReport :: FilePath -> ExitCode -> [String] -> FilePath -> IO ()
expectReport bin want args goldenPath = do
  Output code sout serr <- runL4 bin args
  golden <- readUtf8 goldenPath
  code `shouldBe` want
  unless (scrub sout == scrub golden) $
    expectationFailure $
      "Output does not match golden " ++ goldenPath
      ++ "\n(to update: l4 " ++ unwords args ++ " > " ++ goldenPath
      ++ ", then put $Z3_VERSION where the solver's version is and <a witness the solver found> for each line that ends (found by the solver: ...))"
      ++ "\n--- got ---\n" ++ sout ++ "\n--- golden ---\n" ++ golden ++ "\n--- stderr ---\n" ++ serr
 where
  scrub = unlines . map scrubWitness . lines . scrubSolverVersion
  scrubWitness l
    | "(found by the solver: no candidate input realises this bucket)" `isSuffixOf` l = "          <a witness the solver found>"
    | otherwise = l
