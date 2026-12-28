-- | Black-box tests of @l4 coverage@: the cover points of each decision, its
-- buckets, and the witness or the proof of each, read from the JSON report
-- where it carries them and from targeted lines of the text report where it
-- does not.
module CliTest.Coverage (spec, fixtures) where

import Control.Monad (forM_)
import Data.Aeson (Value (..))
import Data.List (isInfixOf, nub, sort)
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
  [ "assume", "bands", "countdown", "guard-raises", "guarded-leaf", "io", "lazy-field"
  , "many-bands", "no-condition", "or-leaves", "parts", "refuses", "unread", "values", "varies" ]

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

  -- A leaf that raises where its condition is decided without reaching it:
  -- the decision is covered by its conditions as written, says so, and the
  -- status says it is not the finer report.
  it "covers a decision by its conditions as written, and exits 3, where a leaf raises behind its guard" $ withZ3 $ do
    (code, sout, _) <- l4 ["coverage", coverageFixture "guarded-leaf"]
    code `shouldBe` ExitFailure 3
    sout `shouldSatisfy` ("covered by its conditions as written" `isInfixOf`)
    sout `shouldSatisfy` ("instalments = 0" `isInfixOf`)
    (_, env) <- coverageJson [coverageFixture "guarded-leaf"]
    map (stringAt "level") (decisionsIn env) `shouldBe` [Just "rung"]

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

  -- At x = 0 a later guard raises where an earlier one decides: no
  -- combination holds that input, and the solver would call the earlier
  -- guard's combinations impossible.
  it "does not cover a decision whose split would lose an input it answers at" $ withZ3 $ do
    (code, sout, _) <- run Nothing ["coverage", "--color", "never", coverageFixture "guard-raises"]
    code `shouldBe` ExitFailure 3
    sout `shouldSatisfy` ("a condition raises or refuses at x = 0, where the decision still answers" `isInfixOf`)
    sout `shouldNotSatisfy` (any isImpossibleRow . lines)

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

  -- An input no condition reads is tried at one value, and the report says
  -- which, because the answers it prints are only as varied as its inputs.
  it "names the inputs that no condition reads" $ do
    (code, sout, _) <- l4 ["coverage", coverageFixture "unread"]
    code `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("not read by any condition, so tried at one value: income" `isInfixOf`)
    (_, env) <- coverageJson [coverageFixture "unread"]
    [ map stringValue (arrayAt "inputsNoConditionReads" d) | d <- decisionsIn env ] `shouldBe` [[Just "income"]]

  it "covers conditions on dates, text, MAYBE and lists, under a WHERE and in a CONSIDER, and names a field it ignored" $ withZ3 $ do
    (code, sout, _) <- l4 ["coverage", coverageFixture "values"]
    code `shouldBe` ExitSuccess
    forM_
      [ "c1  claim's `the day it was paid` IS NOTHING"
      , "c2  claim's `the day it was paid` IS JUST day"
      , "c1  `is old`"
      , "c1  amounts IS EMPTY"
      , "c1  `the total of` amounts GREATER THAN 1000"
      , "4 decisions covered: 18 buckets, 14 witnessed, 4 impossible"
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
      sout `shouldSatisfy` ("n = -1  gives no answer: it ran past the 1 GiB an evaluation may allocate" `isInfixOf`)
      sout `shouldSatisfy` ("n = 0  gives 0" `isInfixOf`)
    within 30 (run Nothing ["coverage", "--json", coverageFixture "countdown"]) \(_, sout, _) -> do
      env <- decodeOrFail sout
      [ (ins, noAnswer)
        | d <- decisionsIn env, b <- arrayAt "buckets" d, w <- arrayAt "witnesses" b
        , let ins = [ (k, v) | Just o <- [field "inputs" w], (k, v) <- objectStrings o ]
        , Just noAnswer <- [stringAt "noAnswer" w] ]
        `shouldSatisfy` \ws -> map fst ws == [[("n", "-1")]] && all (("1 GiB an evaluation may allocate" `isInfixOf`) . snd) ws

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
