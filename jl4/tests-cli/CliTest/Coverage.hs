-- | Black-box tests of @l4 coverage@: the cover points of each decision, its
-- buckets, and the witness or the proof of each, read from the JSON report
-- where it carries them and from targeted lines of the text report where it
-- does not.
module CliTest.Coverage (spec, fixtures) where

import Control.Monad (forM_)
import Data.Aeson (Value (..))
import Data.List (intercalate, isInfixOf, nub, sort)
import Data.Maybe (fromMaybe)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

import CliTest.Common
import CliTest.Report hiding (fixtures)

coverageFixture :: String -> FilePath
coverageFixture n = fixtureDir </> "coverage" </> (n <> ".l4")

coverageNames :: [String]
coverageNames =
  [ "apart", "assume", "bands", "clock", "countdown", "dates", "guard-raises", "guarded-leaf", "in-answers", "io", "lazy-field", "leap-year"
  , "local-helper", "long-list", "many-bands", "many-in-answers", "missing-days", "no-condition", "no-value", "or-leaves", "parts", "refuses", "same-day", "type-input", "unread"
  , "values", "varies" ]

fixtures :: [FilePath]
fixtures = map coverageFixture coverageNames

spec :: FilePath -> Spec
spec bin = describe "l4 coverage" $ do
  let run = runner bin
      l4 = run Nothing
      coverageJson args = jsonRun run ("coverage" : "--json" : args)

  -- One of the four buckets (the higher band without the lower) is
  -- impossible, and only a solver can say so.
  it "lists the cover points, the buckets, a witness for each and the proof for the impossible one" $ withZ3 $ do
    (code, sout, _) <- l4 ["coverage", coverageFixture "bands"]
    code `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("`rate band`  10:1  4 buckets: 3 witnessed, 1 impossible" `isInfixOf`)
    sout `shouldSatisfy` ("c1  f's income GREATER THAN 100000  14:8" `isInfixOf`)
    sout `shouldSatisfy` ("c2  f's income GREATER THAN 50000  15:8" `isInfixOf`)
    any ((== ["T", "F", "impossible"]) . words) (lines sout) `shouldBe` True
    sout `shouldSatisfy` ("f = Filer OF 100001, TRUE  gives 0.4  (+1 more)" `isInfixOf`)
    sout `shouldSatisfy` ("f = Filer OF 50001, FALSE  gives 0.25  (+5 more)" `isInfixOf`)
    sout `shouldSatisfy` ("f = Filer OF 0, TRUE  gives 0.1  (+5 more)" `isInfixOf`)
    -- `tax due` branches on nothing, and is counted, not listed
    sout `shouldSatisfy` ("1 decision with no condition to branch on not listed" `isInfixOf`)
    sout `shouldSatisfy` ("1 decision covered: 4 buckets, 3 witnessed, 1 impossible" `isInfixOf`)
    -- the solver whose claim the impossible bucket is
    sout `shouldSatisfy` ("solver: Z3 version" `isInfixOf`)

  it "shows the two values between which a condition changes, of a date, a number or a time" $ withZ3 $ do
    (code, sout, _) <- l4 ["coverage", coverageFixture "dates"]
    code `shouldBe` ExitSuccess
    forM_ ["c1", "c2"] \c -> sout `shouldSatisfy` (("the edge of " <> c <> ", at ") `isInfixOf`)
    let edgesOf' name = map (\d -> [ [ (field "is" v, stringAt "answer" v) | v <- arrayAt "between" e ] | e <- arrayAt "edges" d ]) . decisionsIn . snd <$> coverageJson [coverageFixture name]
    -- the last day is in time, and the next is not: whatever dates were found
    dates <- edgesOf' "dates"
    take 1 (concat dates) `shouldBe` [[(Just (Bool True), Just "\"in time\""), (Just (Bool False), Just "\"late\"")]]
    map length dates `shouldBe` [2, 1, 2, 2]
    bands <- edgesOf' "bands"
    take 2 (concat bands) `shouldBe`
      [ [(Just (Bool False), Just "0.25"), (Just (Bool True), Just "0.4")], [(Just (Bool False), Just "0.1"), (Just (Bool True), Just "0.25")] ]
    -- the nearest, and not midnight, where it is no longer after 9 either
    (_, clock, _) <- l4 ["coverage", coverageFixture "clock"]
    forM_ ["08:59:59 Asia/Singapore  F  gives \"closed\"", "09:00:00 Asia/Singapore  T  gives", "31 October 2012 16:59:59 Asia/Singapore  F", "31 October 2012 17:00:00 Asia/Singapore  T"] \said ->
      clock `shouldSatisfy` (said `isInfixOf`)

  it "asks for another time of day where the solver's cannot be written in L4" $ withZ3 $ do
    env <- snd <$> coverageJson [coverageFixture "time-of-day"]
    let found = [ [ (bs, st) | (bs, st, _) <- bucketsOf d ] | d <- decisionsIn env ]
    map length found `shouldBe` [8, 4, 4, 4]
    [ [ bs | (bs, st) <- rows, st == "undecided" ] | rows <- found ] `shouldBe` [[], [[True, True]], [], []]
    [ [ bs | (bs, st) <- rows, st == "impossible" ] | rows <- found ] `shouldBe` [[[True, False, True], [False, True, True], [False, False, True]], [], [[True, False]], [[True, False], [False, True]]]
    (_, sout, _) <- l4 ["coverage", coverageFixture "time-of-day"]
    sout `shouldSatisfy` ("the solver takes a leap second at the end of 12:" `isInfixOf`)

  -- At nought the first condition divides by zero, and was called TRUE there
  it "ends no edge at a value where the condition has no answer" $ withZ3 $ do
    (code, env) <- coverageJson [coverageFixture "edge-raises"]
    code `shouldBe` ExitSuccess
    let ends d = [ [ (field "is" v, stringAt "answer" v, stringAt "error" v) | v <- arrayAt "between" e ] | e <- arrayAt "edges" d ]
        both = [(Just (Bool True), Just "TRUE", Nothing), (Just (Bool False), Just "FALSE", Nothing)]
    map ends (decisionsIn env) `shouldBe` [[both], [], [reverse both]]
    (_, sout, _) <- l4 ["coverage", coverageFixture "edge-raises"]
    forM_ ["heads = 100  T  gives TRUE", "heads = 101  F  gives FALSE"] \said -> sout `shouldSatisfy` (said `isInfixOf`)

  it "takes the time for one more input, so that a rule about TODAY has both its sides" $ withZ3 $ do
    (code, env) <- coverageJson [coverageFixture "clock"]
    code `shouldBe` ExitSuccess
    [ s | d <- decisionsIn env, (_, s, _) <- bucketsOf d, s /= "witnessed" ] `shouldBe` []

  it "takes TODAY for the day it is said to be, in the file's time zone" $ withZ3 $ do
    forM_ [("2026-05-01T00:00:00Z", "1 May 2008 "), ("2025-12-31T17:00:00Z", "1 January 2008 ")] \(now, birthday) -> do
      (_, sout, _) <- l4 ["coverage", coverageFixture "clock", "--fixed-now", now]
      -- the last birthday of an adult, and the first of one who is not
      [ l | l <- lines sout, ("date of birth = " <> birthday) `isInfixOf` l ]
        `shouldSatisfy` any ("gives TRUE" `isInfixOf`)
      sout `shouldNotSatisfy` ("TODAY = " `isInfixOf`)

  -- However the rule is written: with the library, by the calendar, or so that a
  -- missing day runs on into the next month.
  it "says which days have the same last day, as one of them is missing in some months" $ withZ3 $ do
    (_, env) <- coverageJson [coverageFixture "missing-days"]
    let -- a day without its year, of a date, a moment, or the first in a record
        day = unwords . take 2 . dropWhile (`elem` ["Claim", "OF"]) . words
        valueOf e v = maybe "" day (stringAt (fromMaybe "" (stringAt "input" e)) =<< field "inputs" v)
        alike e = ([ day d | Just d <- map stringValue (maybe [] (arrayAt "values") (field "for" e)) ], [ valueOf e v | v <- arrayAt "between" e ])
        january = ["28 January", "29 January", "30 January", "31 January"]
    [ (n, map alike (arrayAt "sameEdges" d)) | d <- decisionsIn env, Just n <- [stringAt "name" d], not (null (arrayAt "sameEdges" d)) ] `shouldBe`
      [ ("`of age`", [(["28 February", "29 February"], ["27 February", "28 February"])])
      , ("`of age by the calendar`", [(["29 February", "1 March"], ["28 February", "1 March"])])
      , ("`of age today`", [(["28 February", "29 February"], ["27 February", "28 February"])])
      , ("`within a month`", [(january, ["28 February", "1 March"])])
      , ("`within a month that runs on`", [(["31 January", "3 February"], ["3 March", "4 March"])])
      , ("`within a month, or on the next working day`", [(january <> ["1 February", "2 February"], ["2 March", "3 March"])])
      -- a leap year, and what is moved is the record with both days
      , ("`answered within a month`", [(drop 1 january, ["29 January", "29 January"])])
      , ("`received within a month`", [(drop 1 january, ["29 February", "1 March"])]) ]
    -- and what depends on such a day is said where no days show it, only there
    [ n | d <- decisionsIn env, Just n <- [stringAt "name" d], Just (Object _) <- [field "missingDay" d] ] `shouldBe` ["`in the month of the birthday or later`"]

  it "says so in words, with the day before and the day after" $ withZ3 $ do
    (_, sout, _) <- l4 ["coverage", coverageFixture "missing-days"]
    sout `shouldSatisfy` ("c1 changes on the same day for the notice = 28 January 2025 to 31 January 2025\n      the reply = 28 February 2025  T  gives \"in time\"\n      the reply = 1 March 2025      F  gives \"late\"" `isInfixOf`)

  -- Each day that is named was asked on both sides of the change that is shown:
  -- the 30th has no answer, and a day with another last hour is not among them. What
  -- the rule gives is left out where it is not the same for all of them, and nothing
  -- is said of the time between two moments.
  it "says of each of these days only what is so for it" $ withZ3 $ do
    (code, sout, _) <- l4 ["coverage", coverageFixture "same-day"]
    code `shouldBe` ExitSuccess
    let sent d = d <> " January 2025 19:00:00 America/New_York"
    forM_
      [ ["c1 changes on the same day for the notice = 28 January 2025 to 31 January 2025", "  the reply = 28 February 2025  T", "  the reply = 1 March 2025      F"]
      , [ "c1 changes on the same day for the notice = 28 January 2025 and 29 January 2025 and 31 January 2025"
        , "  the reply = 28 February 2025  T  gives \"in time\"", "  the reply = 1 March 2025      F  gives \"late\"" ]
      , [ "c1 changes on the same day for sent = 29 January 2024 and 31 January 2024"
        , "  received = 29 February 2024 17:00:00 America/New_York  T  gives \"in time\"", "  received = 29 February 2024 17:00:01 America/New_York  F  gives \"late\"" ]
      , [ "c1 changes on the same day for sent = " <> intercalate " and " (map sent ["28", "29", "30", "31"])
        , "  received = 1 March 2025  T  gives \"in time\"", "  received = 2 March 2025  F  gives \"late\"" ]
      , ["c1 changes on the same day for born = 28 February 2000 and 29 February 2000", "  the day = 27 February 2018  F  gives \"minor\"", "  the day = 28 February 2018  T  gives \"adult\""]
      ] \said -> sout `shouldSatisfy` (unlines (map ("    " <>) said) `isInfixOf`)
    -- the other condition of that rule still says that it depends on such a day
    sout `shouldSatisfy` ("    c2 depends on a day that does not exist, at born = 29 February " `isInfixOf`)

  it "says where it matters how a missing day is counted, where no days show it" $ withZ3 $ do
    (_, sout, _) <- l4 ["coverage", coverageFixture "missing-days", "--decision", "in the month of the birthday or later"]
    sout `shouldSatisfy` ("c1 depends on a day that does not exist, at born = 29 February " `isInfixOf`)
    sout `shouldSatisfy` ("counts as the last day of the month; FALSE, if it counted as the first day of the next month" `isInfixOf`)

  -- An example that is easier to read takes the place of the solver's only where
  -- the evaluator agrees with it, too.
  it "keeps the example a solver found where an easier one is none" $ withZ3 $ do
    (_, env) <- coverageJson [coverageFixture "dates", "--decision", "there are so many later days"]
    [ s | d <- decisionsIn env, (_, s, _) <- bucketsOf d ] `shouldBe` replicate 4 "witnessed"

  -- Three leaves in one condition: every combination of the four cover
  -- points is its own bucket, and each is realised by a candidate input.
  it "counts the leaves of a condition, not the condition" $ do
    (code, sout, _) <- l4 ["coverage", coverageFixture "or-leaves"]
    code `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("16 buckets: 16 witnessed, 0 impossible" `isInfixOf`)
    forM_ (zip [1 :: Int ..] ["category EQUALS Other", "`holds a licence`", "`is dormant`", "`is publicly funded`"]) \(i, text) ->
      sout `shouldSatisfy` (("c" <> show i <> "  " <> text <> "  ") `isInfixOf`)
    (_, env) <- coverageJson [coverageFixture "or-leaves"]
    case decisionsIn env of
      [d] -> do
        let bs = bucketsOf d
        length bs `shouldBe` 16
        [ s | (_, s, _) <- bs ] `shouldSatisfy` all (== "witnessed")
        -- the rule is TRUE only where every cover point is FALSE
        [ (a, nub (map snd ws)) | (a, _, ws) <- bs ]
          `shouldBe` [ (a, [Just (if or a then "FALSE" else "TRUE")]) | (a, _, _) <- bs ]
        -- eight of the twelve kinds of body reach a bucket where the category
        -- is not Other, one where it is
        [ (take 1 a, length ws) | (a, _, ws) <- bs ]
          `shouldBe` [ (take 1 a, if take 1 a == [True] then 1 else 8) | (a, _, _) <- bs ]
        sum [ length ws | (_, _, ws) <- bs ] `shouldBe` 72
        -- the JSON report carries every input of every witness
        nub [ sort (map fst ins) | (_, _, ws) <- bs, (ins, _) <- ws ]
          `shouldBe` [["category", "holds a licence", "is dormant", "is publicly funded"]]
      other -> expectationFailure ("expected one decision, got " ++ show (length other))

  -- The T/F columns already show an input that is a cover point of its own,
  -- so the witness text leaves it out; the JSON report keeps every input.
  it "does not repeat in a witness an input that is itself a cover point" $ do
    (_, sout, _) <- l4 ["coverage", coverageFixture "or-leaves"]
    any ((== words "F F F F witnessed category = Individual gives TRUE (+7 more)") . words) (lines sout) `shouldBe` True
    sout `shouldNotSatisfy` ("holds a licence =" `isInfixOf`)
    withSystemTempDirectory "l4-coverage-columns" \dir -> do
      let file = dir </> "both.l4"
      writeFile file (unlines ["GIVEN a IS A BOOLEAN", "      b IS A BOOLEAN", "GIVETH A BOOLEAN", "DECIDE `both` IF a AND b"])
      (code, text, _) <- l4 ["coverage", file]
      code `shouldBe` ExitSuccess
      any ((== words "T T witnessed gives TRUE") . words) (lines text) `shouldBe` True
      any ((== words "F F witnessed gives FALSE") . words) (lines text) `shouldBe` True

  it "lists a few of the buckets a solver proved impossible and says how to see the rest" $ withZ3 $ do
    (code, sout, _) <- l4 ["coverage", coverageFixture "many-bands"]
    code `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("512 buckets: 10 witnessed, 502 impossible" `isInfixOf`)
    sout `shouldSatisfy` ("... and 494 more impossible (--all lists them)" `isInfixOf`)
    length (filter isImpossibleRow (lines sout)) `shouldBe` 8
    (code', sout', _) <- l4 ["coverage", "--all", coverageFixture "many-bands"]
    code' `shouldBe` ExitSuccess
    sout' `shouldNotSatisfy` ("more impossible" `isInfixOf`)
    length (filter isImpossibleRow (lines sout')) `shouldBe` 502

  -- A condition that raises, REFUSEs or is about what is not there has no value
  -- at that input, and the input is in a row that says so.
  it "gives an input at which a condition has no value a row of its own" $ withZ3 $ do
    let rows = tableOf . lines
    (code, sout, _) <- l4 ["coverage", coverageFixture "guarded-leaf"]
    code `shouldBe` ExitSuccess
    [ r | r <- rows sout, "–" `elem` fst r ] `shouldBe` [(["T", "–", "F"], "witnessed instalments = 0 gives FALSE")]
    sout `shouldSatisfy` ("–  the condition has no value there" `isInfixOf`)
    (_, env) <- coverageJson [coverageFixture "guarded-leaf"]
    map (stringAt "level") (decisionsIn env) `shouldBe` [Just "leaf"]
    [ (map fst ws, answer) | d <- decisionsIn env, b <- arrayAt "buckets" d, Null `elem` arrayAt "assignment" b
                           , let ws = [ (ins, ()) | w <- arrayAt "witnesses" b, Just o <- [field "inputs" w], let ins = objectStrings o ]
                           , let answer = [ a | w <- arrayAt "witnesses" b, Just a <- [stringAt "answer" w] ] ]
      `shouldBe` [([[("instalments", "0")]], ["FALSE"])]
    (_, guards, _) <- l4 ["coverage", coverageFixture "guard-raises"]
    [ r | r <- rows guards, "–" `elem` fst r ] `shouldBe` [(["T", "–"], "witnessed x = 0 gives 1")]

  it "says so for a field that is not there, and for a rule that REFUSEs, and takes no REFUSE for a condition" $ withZ3 $ do
    (code, sout, _) <- l4 ["coverage", coverageFixture "no-value"]
    code `shouldBe` ExitSuccess
    [ r | r <- tableOf (lines sout), "–" `elem` fst r ] `shouldBe`
      [ (["T", "–"], "witnessed seats = 0 gives \"none\"")
      , (["F", "–", "T"], "witnessed ticket = Pass OF 0 gives FALSE (+3 more)")
      , (["T", "–"], "witnessed year = 0 gives FALSE (+1 more)")
      , (["F", "–"], "witnessed year = 0 gives a refusal: no fee is known before 2000 (+1 more)") ]
    sout `shouldNotSatisfy` ("c1  REFUSE" `isInfixOf`)
    sout `shouldNotSatisfy` ("c2  REFUSE" `isInfixOf`)

  it "knows which remainders of one number go together" $ withZ3 $ do
    (code, sout, _) <- l4 ["coverage", coverageFixture "leap-year"]
    code `shouldBe` ExitSuccess
    [ cells | (cells, said) <- tableOf (lines sout), said == "impossible" ] `shouldBe`
      map (map pure) ["TFT", "FTT", "FTF", "FFT"]

  -- What an answer branches on is a condition of the decision too.
  it "covers the conditions in answers, in ELSE IFs, in sums and in the definitions an answer reads" $ withZ3 $ do
    (code, env) <- coverageJson [coverageFixture "in-answers"]
    code `shouldBe` ExitSuccess
    [ (name, map (stringAt "text") (arrayAt "coverPoints" d)) | d <- decisionsIn env, Just name <- [stringAt "name" d] ] `shouldBe`
      [ ("`the entry fee`", map Just ["age LESS THAN 6", "age LESS THAN 18", "member"])
      , ("`the bill`", [Just "late"])
      , ("`which are high`", map Just ["a GREATER THAN 0", "`is high` (a GREATER THAN 7)", "`is high` (b GREATER THAN 7)"])
      , ("`is overdue`", [Just "`brought back` GREATER THAN (lent PLUS 21)"]) ]
    map (stringAt "level") (decisionsIn env) `shouldBe` replicate 4 (Just "leaf")

  it "leaves out the conditions in the answers where they are too many, names them, and exits 3" $ withZ3 $ do
    (code, sout, _) <- l4 ["coverage", coverageFixture "many-in-answers"]
    code `shouldBe` ExitFailure 3
    sout `shouldSatisfy` ("covered without the conditions in its answers: 13 separate conditions, past the limit of 12" `isInfixOf`)
    sout `shouldSatisfy` ("left out: n EQUALS 1, n EQUALS 2," `isInfixOf`)
    (_, env) <- coverageJson [coverageFixture "many-in-answers"]
    [ (stringAt "level" d, length (arrayAt "conditionsLeftOut" d)) | d <- decisionsIn env ] `shouldBe` [(Just "outside answers", 12)]

  it "covers a rule that takes a type" $ do
    (code, sout, _) <- l4 ["coverage", coverageFixture "type-input"]
    code `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("1 decision covered: 2 buckets, 2 witnessed" `isInfixOf`)

  -- Without a solver the impossible bucket is neither reached nor proved, and
  -- a script must not read that as covered.
  it "leaves a bucket undecided, and exits 2, when there is no solver to decide it" $
    withoutSolvers \env -> do
      (code, sout, _) <- run (Just env) ["coverage", coverageFixture "bands"]
      code `shouldBe` ExitFailure 2
      sout `shouldSatisfy` ("UNDECIDED" `isInfixOf`)
      sout `shouldSatisfy` ("no SMT solver was found" `isInfixOf`)

  it "fails with a named reason when Z3_EXE names a file that does not exist, exit 1" $ do
    env <- envWith [("Z3_EXE", "/nonexistent/z3")]
    (code, _, serr) <- run (Just env) ["coverage", coverageFixture "bands"]
    code `shouldBe` ExitFailure 1
    serr `shouldSatisfy` ("Z3_EXE is set to /nonexistent/z3, which does not exist" `isInfixOf`)

  it "asks the solver again before it calls a combination impossible on a cautious reading of a record" $ withZ3 $ do
    (code, env) <- coverageJson [coverageFixture "lazy-field"]
    code `shouldBe` ExitSuccess
    [ (bs, st, map fst (take 1 ws)) | d <- decisionsIn env, stringAt "name" d == Just "rule", (bs, st, ws) <- bucketsOf d ]
      `shouldBe`
        [ ([True, True], "witnessed", [[("x", "7 DIVIDED BY 3")]]), ([True, False], "impossible", [])
        , ([False, True], "witnessed", [[("x", "0")]]), ([False, False], "impossible", []) ]

  it "carries the same report as JSON" $ withZ3 $ do
    (code, env) <- coverageJson [coverageFixture "bands"]
    code `shouldBe` ExitSuccess
    field "ok" env `shouldBe` Just (Bool True)
    intAt "withoutCondition" env `shouldBe` Just 1
    case decisionsIn env of
      [d] -> do
        stringAt "level" d `shouldBe` Just "leaf"
        map (stringAt "text") (arrayAt "coverPoints" d)
          `shouldBe` [Just "f's income GREATER THAN 100000", Just "f's income GREATER THAN 50000"]
        [ (a, s, length ws, take 1 ws) | (a, s, ws) <- bucketsOf d ]
          `shouldBe` [ ([True, True], "witnessed", 2, [([("f", "Filer OF 100001, TRUE")], Just "0.4")])
                     , ([True, False], "impossible", 0, [])
                     , ([False, True], "witnessed", 6, [([("f", "Filer OF 50001, FALSE")], Just "0.25")])
                     , ([False, False], "witnessed", 6, [([("f", "Filer OF 0, TRUE")], Just "0.1")]) ]
      other -> expectationFailure ("expected one decision in the JSON report, got " ++ show (length other))

  -- Every income that is not above 1000 lands in one bucket and has its own
  -- allowance, so the bucket has three answers, and the row must not read as
  -- if it had one.
  it "says when the answers inside one bucket differ" $ do
    (code, sout, _) <- l4 ["coverage", coverageFixture "varies"]
    code `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("answers differ: 0, 50, 49.95" `isInfixOf`)
    sout `shouldSatisfy` ("income = 999  gives 49.95" `isInfixOf`)
    -- the other bucket has one input and one answer, and says so plainly
    any ((== words "T witnessed income = 1001 gives 100.1") . words) (lines sout) `shouldBe` True

  -- An input no condition reads is tried at the values any input of its kind
  -- is, not at one, and the report says which it is, because an answer can vary
  -- with it though no bucket does.
  it "names the inputs that no condition reads" $ do
    (code, sout, _) <- l4 ["coverage", coverageFixture "unread"]
    code `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("not read by any condition below (tried at the same values as any input of the same kind, so the answers below may vary with them): income" `isInfixOf`)
    (_, env) <- coverageJson [coverageFixture "unread"]
    [ map stringValue (arrayAt "inputsNoConditionReads" d) | d <- decisionsIn env ] `shouldBe` [[Just "income"]]

  -- A test in a part that has inputs of its own is asked for each value it is
  -- given, so an input of the decision has no row for it.
  it "names the conditions it does not count, in a local rule or a function written out in place, and exits 3" do
    (code, sout, _) <- l4 ["coverage", coverageFixture "apart"]
    code `shouldBe` ExitFailure 3
    forM_
      [ "left out, in a local definition or function with inputs of its own: n GREATER THAN 100"
      , "left out, in a local definition or function with inputs of its own: p GREATER THAN 200"
      , "`the band`  21:1  every condition is in a local definition or function with inputs of its own"
      , "2 with a condition left out; 1 decision not covered" ] \said -> sout `shouldSatisfy` (said `isInfixOf`)
    (_, env) <- coverageJson [coverageFixture "apart"]
    [ map stringValue (arrayAt "conditionsLeftOut" d) | d <- decisionsIn env ] `shouldBe` [[Just "n GREATER THAN 100"], [Just "p GREATER THAN 200"], []]

  -- What a list rule gives is known for 20 items. Where a longer list may leave
  -- a condition without a value, the row for that is not passed over in silence;
  -- where no list can, nothing is said.
  it "says that a combination may be missing where a longer list may have it" $ withZ3 $ do
    (code, sout, _) <- l4 ["coverage", coverageFixture "long-list"]
    code `shouldBe` ExitFailure 2
    forM_ ["a combination with – may be missing: ", "`go` calls itself more than 20 times", "1 with a combination that may be missing"] \said -> sout `shouldSatisfy` (said `isInfixOf`)
    (_, env) <- coverageJson [coverageFixture "long-list"]
    [ stringAt "mayBeMissing" d /= Nothing | d <- decisionsIn env ] `shouldBe` [True, False, False]
    (_, deep, _) <- l4 ["coverage", "--depth", "30", coverageFixture "long-list"]
    any ((== ["–"]) . take 1 . words) (lines deep) `shouldBe` True
    -- where only a longer list has a combination, that is what the row says
    forM_ ["what is undecided depends on:", "1 undecided"] \said -> sout `shouldSatisfy` (said `isInfixOf`)
    sout `shouldNotSatisfy` ("please report it" `isInfixOf`)
    deep `shouldNotSatisfy` ("undecided" `isInfixOf`)

  -- A helper in the decision's own WHERE is looked at as one outside it is.
  it "notices that a helper in the decision's own WHERE may never end" $ withZ3 $ do
    (code, sout, _) <- l4 ["coverage", coverageFixture "local-helper"]
    code `shouldBe` ExitFailure 3
    sout `shouldSatisfy` ("a recursion with no end?" `isInfixOf`)
    (_, env) <- coverageJson [coverageFixture "local-helper"]
    [ (stringAt "name" d, field "covered" d, stringAt "mayBeMissing" d) | d <- decisionsIn env ]
      `shouldMatchList` [(Just "`the notice`", Just (Bool False), Nothing), (Just "`the stay`", Just (Bool True), Nothing)]

  it "covers conditions on dates, text, MAYBE and lists, under a WHERE and in a CONSIDER, and names a field it ignored" $ withZ3 $ do
    (code, sout, _) <- l4 ["coverage", coverageFixture "values"]
    code `shouldBe` ExitSuccess
    forM_
      [ "c1  claim's `the day it was paid` IS NOTHING"
      , "c2  claim's `the day it was paid` IS JUST day"
      , "c3  day AT MOST Date 30 6 2026"
      , "c1  `is old`"
      , "c1  amounts IS EMPTY"
      , "c1  `the total of` amounts GREATER THAN 1000"
      , "4 decisions covered: 23 buckets, 15 witnessed, 8 impossible"
      , "ignored, as no rule asked about reads it: `how it is scored`" ] \said ->
        sout `shouldSatisfy` (said `isInfixOf`)

  -- A file with an error is covered where it is sound, and says what is not.
  it "leaves out what has an error and what reads it, names both, covers the rest, and exits 1" $ withZ3 $ do
    (code, sout, serr) <- l4 ["coverage", coverageFixture "parts"]
    code `shouldBe` ExitFailure 1
    serr `shouldSatisfy` ("could not be checked in full" `isInfixOf`)
    sout `shouldSatisfy` ("it reads `the wrong rule`, which is left out" `isInfixOf`)
    sout `shouldSatisfy` ("1 decision covered: 2 buckets, 2 witnessed" `isInfixOf`)
    (_, env) <- coverageJson ["--depth", "5", coverageFixture "parts"]
    [ stringAt "name" l | l <- arrayAt "leftOut" env ] `shouldBe` map Just ["`the wrong rule`", "`reads the wrong rule`"]
    intAt "depth" env `shouldBe` Just 5

  it "refuses a --decision that names nothing, exit 1" $ do
    (code, _, serr) <- l4 ["coverage", "--decision", "no such rule", coverageFixture "bands"]
    code `shouldBe` ExitFailure 1
    serr `shouldSatisfy` ("no decision named no such rule" `isInfixOf`)

  it "does not call a file with nothing to cover covered: exit 3" $ do
    (code, sout, _) <- l4 ["coverage", coverageFixture "no-condition"]
    code `shouldBe` ExitFailure 3
    sout `shouldSatisfy` ("nothing covered" `isInfixOf`)

  -- Coverage evaluates a rule at many inputs: a FETCH would make a request
  -- at each one, so a decision that reaches one is not covered, and says why.
  it "does not cover a decision that performs I/O, and covers the one beside it" $ do
    (code, sout, _) <- l4 ["coverage", coverageFixture "io"]
    code `shouldBe` ExitFailure 3
    sout `shouldSatisfy` ("not covered:" `isInfixOf`)
    any (\l -> "`the rate source`" `isInfixOf` l && "it performs I/O (FETCH or POST)" `isInfixOf` l) (lines sout)
      `shouldBe` True
    (_, env) <- coverageJson [coverageFixture "io"]
    [ (stringAt "name" d, field "covered" d) | d <- decisionsIn env ]
      `shouldBe` [ (Just "`the rate source`", Just (Bool False)), (Just "`the income is taxable`", Just (Bool True)) ]
    [ why | d <- decisionsIn env, Just why <- [stringAt "why" d] ]
      `shouldSatisfy` all ("performs I/O" `isInfixOf`)

  -- A witness is an input to the decision; an ASSUME is not one of its inputs.
  it "does not cover a decision that reads an ASSUME, and says why" $ do
    (code, sout, _) <- l4 ["coverage", coverageFixture "assume"]
    code `shouldBe` ExitFailure 3
    sout `shouldSatisfy` ("it reads the ASSUME `the threshold`, which an input cannot supply: make it a GIVEN of the rule" `isInfixOf`)
    sout `shouldSatisfy` ("nothing covered; 1 decision not covered" `isInfixOf`)
    (_, env) <- coverageJson [coverageFixture "assume"]
    [ field "covered" d | d <- decisionsIn env ] `shouldBe` [Just (Bool False)]

  -- At n = -1 the countdown never ends. That evaluation is bounded by its
  -- allocation, named as given up, and the rest of the report stands.
  it "gives up on an input at which a decision recurses with no end, says so, and finishes" $ do
    within 30 (run Nothing ["coverage", coverageFixture "countdown"]) \(code, sout, _) -> do
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("n = -1  gives no answer: stopped at a limit: I stopped evaluating: it took more than 100000 steps" `isInfixOf`)
      sout `shouldSatisfy` ("n = 0  gives 0" `isInfixOf`)
    within 30 (run Nothing ["coverage", "--json", coverageFixture "countdown"]) \(_, sout, _) -> do
      env <- decodeOrFail sout
      [ (ins, noAnswer)
        | d <- decisionsIn env, b <- arrayAt "buckets" d, w <- arrayAt "witnesses" b
        , let ins = [ (k, v) | Just o <- [field "inputs" w], (k, v) <- objectStrings o ]
        , Just noAnswer <- [stringAt "noAnswer" w] ]
        `shouldSatisfy` \ws -> map fst ws == [[("n", "-1")]] && all (("it took more than 100000 steps" `isInfixOf`) . snd) ws
    -- with no step bound, the allocation bound is what stops it
    within 30 (run Nothing ["coverage", "--max-steps", "none", coverageFixture "countdown"]) \(code, sout, _) -> do
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("n = -1  gives no answer: it ran past the 1 GiB an evaluation may allocate" `isInfixOf`)

  -- A REFUSE is a designed outcome, shown as the answer apart from an error.
  it "shows where a decision REFUSEs, with its reason, as an answer and not an error" $ withZ3 $ do
    (code, sout, _) <- run Nothing ["coverage", "--color", "never", coverageFixture "refuses"]
    code `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("year = 0  gives a refusal: this schedule is not encoded for years before 2000" `isInfixOf`)
    sout `shouldSatisfy` ("year = 2000  gives 100" `isInfixOf`)
    sout `shouldNotSatisfy` ("error" `isInfixOf`)
    (_, env) <- jsonRun run ["coverage", "--json", coverageFixture "refuses"]
    [ (ins, refusal, stringAt "error" w)
      | d <- decisionsIn env, b <- arrayAt "buckets" d, w <- arrayAt "witnesses" b
      , let ins = [ (k, v) | Just o <- [field "inputs" w], (k, v) <- objectStrings o ]
      , Just refusal <- [stringAt "refusal" w] ]
      `shouldBe` [ ([("year", y)], "this schedule is not encoded for years before 2000", Nothing) | y <- ["0", "1999"] ]

  reportSpec bin "coverage" (coverageFixture "varies") "l4 coverage"

-- | A bucket row of the text report that says the bucket is impossible.
isImpossibleRow :: String -> Bool
isImpossibleRow l = case reverse (words l) of
  "impossible" : cells -> not (null cells) && all (`elem` ["T", "F"]) cells
  _ -> False

-- | The rows of the text report: what each condition is, and the rest of the
-- line.
tableOf :: [String] -> [([String], String)]
tableOf ls = [ (cells, unwords rest) | l <- ls, let (cells, rest) = span (`elem` ["T", "F", "–"]) (words l), not (null cells), rest /= [], take 1 rest /= ["the"] ]

-- | Each bucket of a decision in a coverage JSON report: its assignment, its
-- status, and its witnesses, each with its inputs and the decision's answer.
bucketsOf :: Value -> [([Bool], String, [([(String, String)], Maybe String)])]
bucketsOf d =
  [ ( [ x | Bool x <- arrayAt "assignment" b ]
    , fromMaybe "" (stringAt "status" b)
    , [ (maybe [] objectStrings (field "inputs" w), stringAt "answer" w) | w <- arrayAt "witnesses" b ] )
  | b <- arrayAt "buckets" d ]

-- | Run the body with an environment in which no solver can be found: @PATH@
-- is an empty directory of its own, and @Z3_EXE@ and @CVC5_EXE@ are unset.
withoutSolvers :: ([(String, String)] -> IO ()) -> IO ()
withoutSolvers body = withSystemTempDirectory "l4-no-solver" \dir -> body =<< envWithPath dir
