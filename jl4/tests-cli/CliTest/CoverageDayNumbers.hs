-- | Black-box tests for @l4 coverage@ over a day number: the report of each fixture in
-- @fixtures/coverage-day-numbers/@ and its exit status, and a differential test against
-- the evaluator (VERIFICATION-BACKEND-LOWERING-SPEC, the amendment of 2026-12-20 on
-- @l4 coverage@ reading day numbers, under R-V7).
--
-- The silent risk of reading a day number is a bucket reported __proved impossible__
-- that some input does realise: nothing but the solver says so, and a wrong
-- encoding of the calendar's day numbers (the closed form of @DATE_SERIAL@, the facts
-- stated at each use, the order of two dates) would say it without a word. The
-- differential test puts each of a few decisions of one to two inputs (a DATE, a
-- NUMBER, or both, or two DATEs) and two to four conditions to the evaluator at a
-- sample of the inputs (every date of the years about each leap day and century that
-- the conditions can tell apart, year 0 and the years before it; each of a list of dates
-- with every whole number of days from -400 to 400 after it; a run of day numbers or
-- of months about the boundaries), and requires that
--
-- * no bucket reported proved impossible is realised by any of those inputs,
-- * every bucket reported witnessed has, at each of its witnesses, exactly the
--   truth values of its own combination, as the evaluator reads them there, and
-- * every combination some input realises is a bucket reported witnessed.
--
-- The sample is what keeps this to a few seconds for each decision; the
-- conditions of those that have one date were also run over every date from
-- 0001-01-01 to 2100-12-31 and the years -4 to 0 (see the specification).
module CliTest.CoverageDayNumbers (spec, fixtures) where

import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KM
import Data.Foldable (toList)
import qualified Data.ByteString.Lazy.Char8 as BSL8
import Data.Bits (testBit, (.|.))
import Data.Char (isSpace)
import Data.List (intercalate, isInfixOf, isPrefixOf, stripPrefix)
import Data.IORef (newIORef, readIORef, writeIORef)
import qualified Data.Text as T
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

import CliTest.Common
import CliTest.CoverageDates (arrayAt, boolsAt, expectReport, statusOf)
import CliTest.Prove (StubReply (..), stubUnsat, withStubSolvers)

-- | The files these tests read, checked before hspec runs anything.
fixtures :: [FilePath]
fixtures = [ dir </> f | f <- sources <> goldens ]
 where
  goldens = [ "expected" </> n <> ".txt" | n <- names <> ["step-bound-drop", "step-bound-none"] ]
  names = [ "from-serial", "rule-around-date", "library-date", "plus-days", "days-between", "plus-months", "date-boundary", "one-date-two-paths", "own-plus-days", "own-plus-days-let" ]
  sources = [ n <> ".l4" | n <- names <> ["beyond-a-million-months", "step-bound-drop", "step-bound-guard", "step-bound-witness", "step-bound-default", "step-bound-left-out", "step-bound-hidden-guard", "step-bound-replays", "step-bound-product", "step-bound-swapped", "step-bound-range", "step-bound-modulo", "step-bound-modulo-only", "step-bound-divided", "step-bound-answers-vary", "step-bound-answers-budget", "step-bound-tiers", "step-bound-tiers-many", "step-bound-answers-windowed", "step-bound-answer-window", "step-bound-record-window"] ]

dir :: FilePath
dir = "tests-cli/fixtures/coverage-day-numbers"

spec :: FilePath -> Spec
spec bin = describe "l4 coverage, over a day number" $ do
  describe "the report" $ do
    -- The status is part of the claim, so it is asserted. Each report is that of the decisions the command asks for (every decision of
    -- the file, but for `rule-around-date.l4`, whose rule around the library's Date is a decision of the file with no condition).
    it "covers DATE_FROM_SERIAL at two arguments in one decision, and the day number of a date made from a number" $ withZ3 $
      expectReport bin ExitSuccess ["coverage", "--all", dir </> "from-serial.l4"] (dir </> "expected/from-serial.txt")
    it "covers a rule around the library's Date called at two arguments, and the library's Date at months 0, 13 and 25" $ withZ3 $
      expectReport bin ExitSuccess ["coverage", "--all", "--decision", "months counted on", dir </> "rule-around-date.l4"] (dir </> "expected/rule-around-date.txt")
    it "covers the library's Date at a month and at a day outside the month" $ withZ3 $
      expectReport bin ExitSuccess ["coverage", "--all", dir </> "library-date.l4"] (dir </> "expected/library-date.txt")
    it "covers a ladder over a date some days after another" $ withZ3 $
      expectReport bin ExitSuccess ["coverage", "--all", dir </> "plus-days.l4"] (dir </> "expected/plus-days.txt")
    it "covers the days between two dates" $ withZ3 $
      expectReport bin ExitSuccess ["coverage", "--all", dir </> "days-between.l4"] (dir </> "expected/days-between.txt")
    it "covers months added to a date, by a rule of the file and by the library's `add months`" $ withZ3 $
      expectReport bin ExitSuccess ["coverage", "--all", dir </> "plus-months.l4"] (dir </> "expected/plus-months.txt")
    -- A boundary written with the library's Date is not a candidate, one written as DATE_FROM_DMY is: what a combination of a ladder at
    -- that boundary then shows.
    it "finds the combination at a boundary written with the library's Date at a date the solver chooses, and at the boundary where it is written as DATE_FROM_DMY" $ withZ3 $
      expectReport bin ExitSuccess ["coverage", "--all", dir </> "date-boundary.l4"] (dir </> "expected/date-boundary.txt")
    it "covers one date compared as a date and by its day number, with a day number read as a number in the same decision" $ withZ3 $
      expectReport bin ExitSuccess ["coverage", "--all", dir </> "one-date-two-paths.l4"] (dir </> "expected/one-date-two-paths.txt")

  -- The evaluator counts the library's Date by a recursion that goes deeper with each month, and stops with a stack overflow at a depth of
  -- 1,000,000, which a month of about 500,000 reaches (measured 2026-12-22: a value at `Date 1 498750 2020`, a stack overflow at
  -- `Date 1 499999 2020`). A month the solver chooses beyond that is a witness the replay cannot read, and `l4 coverage` calls it an encoding defect,
  -- where `l4 prove` calls it a limit. Pinned as it is, not changed (decided by Claude 2026-12-20, pending Meng's review).
  -- Measured 2026-12-20 on nye: 18.6 s under z3 4.16.0, 4.13.0 and 4.8.9, almost all of it the evaluator's recursion.
  -- The ladder diagram reads a call of `__PLUS__` back as the built-in's node only where the call is of the built-in (legalese/l4-ide#1133), and the library's
  -- `__PLUS__` of a date and a number is a rule of `daydate.l4`, a call lowered by its body. A file that defines the operator at those types itself
  -- has its own definition lowered by its body, a local one that takes parameters or a function that a LET binds is refused by name (checked
  -- against the evaluator with the differential of the specification, 2026-12-20; decided by Claude 2026-12-20, pending Meng's review).
  describe "a file's own operator over a date and a number of days" $
    it "reads the file's own top-level `__PLUS__` by its body, and refuses a local one by name" $ withZ3 $
      expectReport bin (ExitFailure 3) ["coverage", "--all", dir </> "own-plus-days.l4"] (dir </> "expected/own-plus-days.txt")

  -- The same operator as a function that a LET binds, apart from the file that defines it at the top level, because a LET over the name of a rule of the same file is
  -- refused by the checker (legalese/l4-ide#1587; decided by Claude 2026-12-30, pending Meng's review).
  describe "a LET-bound operator over a date and a number of days" $
    it "refuses a call of a function that a LET binds, by name" $ withZ3 $
      expectReport bin (ExitFailure 3) ["coverage", "--all", dir </> "own-plus-days-let.l4"] (dir </> "expected/own-plus-days-let.txt")

  -- With the step bound taken away (`--max-steps none`), the evaluator's own stop at its recursion depth is what ends the replay of
  -- the solver's witness, and that is reported as it was before the bound (18.6 s on nye, 2026-12-20). With the default bound
  -- the replay goes over the step bound first, a month of 1.17 million or more being far past it, and the report says so
  -- (decided by Claude 2026-12-22, pending Meng's review).
  describe "a month beyond the evaluator's recursion depth" $ do
    it "reports the stop of the evaluator at a month the solver chose as an encoding defect, and not as a limit, where there is no step bound" $ withZ3 $ do
      Output code soutRaw _ <- runL4 bin ["coverage", "--all", "--max-steps", "none", dir </> "beyond-a-million-months.l4"]
      let sout = filter (/= '\r') soutRaw
      code `shouldBe` ExitFailure 2
      sout `shouldSatisfy` ("(Date OF 1, m, 2020) AT LEAST (DATE_FROM_DMY OF 1, 1, 100000)" `isInfixOf`)
      sout `shouldSatisfy` ("UNDECIDED: the solver's witness for a combination does not realise it in L4 (an encoding defect)" `isInfixOf`)
      sout `shouldSatisfy` ("1 proved impossible by" `isInfixOf`)
    it "reports it as the step limit, naming --max-steps, at the default bound" $ withZ3 $ do
      Output code soutRaw _ <- runL4 bin ["coverage", "--all", dir </> "beyond-a-million-months.l4"]
      let sout = filter (/= '\r') soutRaw
      code `shouldBe` ExitFailure 2
      sout `shouldSatisfy` ("(--max-steps), so L4 did not confirm it" `isInfixOf`)
      sout `shouldNotSatisfy` ("an encoding defect" `isInfixOf`)
      sout `shouldSatisfy` ("1 proved impossible by" `isInfixOf`)

  -- What the solver is asked, and what is done with its answers, where its first witness for a combination goes over the step
  -- bound, pinned on every POSIX machine with a stub in z3's place: which witness a real solver chooses varies with its version and
  -- its build, so with a real one these examples reach the second question on some machines only. The stub is given, for the
  -- combination where the month is on or after the 13th (`halved` of `step-bound-divided.l4`), a month of 6000 as the first
  -- witness, which costs about 12000 steps, and answers a question with windows by which of them it holds: a window of 4096 on `x`
  -- has the witness `m = 13, x = 3000`, a narrower one on `x` has none, and a window of 16 on `m` has `m = 13`. The combination
  -- where the month is before the 13th is said impossible, which these examples do not read (decided by Claude 2026-12-30,
  -- pending Meng's review).
  describe "a solver's witness that takes more steps than the bound, with a stub in the solver's place" $ do
    let sat model = Says ("sat\n" <> model) 0
        unknown = Says "unknown\n(error \"model is not available\")" 0
        halvedModel m = sat ("((|l4_m| " <> m <> ") (|l4_x| 3000.0))")
        -- the combination where the month is before the 13th is said impossible: it is the one whose question has this line
        monthBefore13 = ("(assert (not (|l4_____GEQ____|", stubUnsat)
        run fixture decision replies fallback = do
          result <- newIORef (ExitSuccess, "", [])
          withStubSolvers [("z3", Versioned "Z3 version 4.13.0 - 64 bit" (ByPosition replies fallback))] \stubDir env -> do
            Output code soutRaw _ <- runL4WithEnv (Just env) bin (["coverage", "--all", "--max-steps", "3000"] <> concat [ ["--decision", d] | d <- decision ] <> [dir </> fixture])
            asked <- readFile (stubDir </> "z3.all")
            length asked `seq` writeIORef result (code, filter (/= '\r') soutRaw, windowsOf asked)
          readIORef result
        runHalved replies = run "step-bound-divided.l4" ["halved"] (monthBefore13 : replies) (halvedModel "6000.0")
        widths = ["16.0", "64.0", "256.0", "1024.0", "4096.0", "6128.0"]
        -- the rows with this prefix: there are some (so that a changed format fails here, and does not pass for want of a row), and each satisfies this
        rowsAre sout prefix p = do
          let rows = [ l | l <- lines sout, prefix `isPrefixOf` l ]
          rows `shouldSatisfy` (not . null)
          rows `shouldSatisfy` all p
        witnessedRow = ("witnessed by 1 input; L4 answers TRUE" `isInfixOf`)
        over = "UNDECIDED: the solver's witness for a combination takes more than 3000 steps to evaluate in L4 (--max-steps), so L4 did not confirm it"
    it "asks again for a witness in a window about zero that widens, one input at a time, and replays what it is given" $ do
      (code, sout, asked) <- runHalved [("(<= |l4_x| 4096.0)", halvedModel "13.0"), ("(<= |l4_x| ", stubUnsat), ("(<= |l4_m| 16.0)", halvedModel "13.0")]
      -- the two combinations whose first question had no window, then the windows: `m` at 16, and `x` at each width up to 4096 with that of `m` kept
      asked `shouldBe`
        ( [[], []]
          <> [ [("|l4_m|", "16.0")] ]
          <> [ [("|l4_m|", "16.0"), ("|l4_x|", w)] | w <- take 5 widths ] )
      rowsAre sout "    T  T " witnessedRow
      sout `shouldSatisfy` ("m = 13, x = 3000 gives TRUE (found by the solver" `isInfixOf`)
      sout `shouldNotSatisfy` ("UNDECIDED" `isInfixOf`)
      code `shouldBe` ExitSuccess
    it "leaves an input that has no model at any width free, and goes on to the next, with the model that it has" $ do
      (code, sout, asked) <- runHalved [("(<= |l4_x| ", stubUnsat), ("(<= |l4_m| 16.0)", halvedModel "13.0")]
      -- `m` is held at 16, and `x` has no window at any width up to four times the sum of the numbers the rule writes (4 x (16 + 1516))
      asked `shouldBe` ([[], []] <> [ [("|l4_m|", "16.0")] ] <> [ [("|l4_m|", "16.0"), ("|l4_x|", w)] | w <- widths ])
      rowsAre sout "    T  T " witnessedRow
      code `shouldBe` ExitSuccess
    it "leaves the combination undecided, with the words that it had, where no window has a witness, and never calls it impossible" $ do
      (code, sout, asked) <- runHalved [("(assert (and (<= (- ", stubUnsat)]
      -- every input is asked at every width, the first of them with nothing before it
      asked `shouldBe` ([[], []] <> [ [("|l4_m|", w)] | w <- widths ] <> [ [("|l4_x|", w)] | w <- widths ])
      rowsAre sout "    T  T " (over `isInfixOf`)
      rowsAre sout "    F  T " ("proved impossible" `isInfixOf`)
      code `shouldBe` ExitFailure 2
    it "stops at a window that the solver does not answer, asks for no wider one nor for another input, and leaves the combination undecided with the words that it had" $ do
      (code, sout, asked) <- runHalved [("(assert (and (<= (- ", unknown)]
      asked `shouldBe` ([[], []] <> [ [("|l4_m|", "16.0")] ])
      rowsAre sout "    T  T " (over `isInfixOf`)
      code `shouldBe` ExitFailure 2
    -- `step-bound-replays.l4`: every witness that the stub gives goes over the bound, and no window has an answer (`unknown`), so a window is
    -- asked for after each of the first 7 replays that went over, and not after the 8th, which spent the search's count of 8.
    it "asks for no window once the search's count is spent by the replay that went over the bound" $ do
      (code, sout, asked) <- run "step-bound-replays.l4" [] [("(assert (and (<= (- ", unknown)]
        (sat "((|l4_m| 6000.0) (|l4_a| true) (|l4_b| true) (|l4_c| true) (|l4_d| true))")
      length (filter (not . null) asked) `shouldBe` 7
      length (filter (over `isInfixOf`) (lines sout)) `shouldBe` 8
      sout `shouldSatisfy` ("UNDECIDED: not replayed: 8 evaluations of this decision went over the bound (--max-steps)" `isInfixOf`)
      code `shouldBe` ExitFailure 2
    -- `step-bound-answer-window.l4`: the first witness of the combination where `x` is at least 1000 and the month is before the 13th has a month of
    -- -1209.5, at which the conditions are within the bound and the answer is not, so the window is asked for after the answer: `x` at 1024, the first
    -- width that holds the 1000 that it needs, and then `m` at 16 with that kept; the witness of the window has a month of 1.5, and an answer within the bound.
    it "asks again where the conditions at the witness are within the bound and the answer is not" $ do
      let model m = sat ("((|l4_x| 1000.0) (|l4_m| " <> m <> "))")
      (code, sout, asked) <- run "step-bound-answer-window.l4" [] [("(<= |l4_m| 16.0)", model "1.5"), ("(<= |l4_x| 1024.0)", model "1.5"), ("(<= |l4_x| ", stubUnsat), ("(assert (not (|l4_____GEQ____|", model "(- (/ 2419.0 2.0))")]
        (model "13.0")
      asked `shouldBe`
        ( [[]] <> [ [("|l4_x|", w)] | w <- ["16.0", "64.0", "256.0", "1024.0"] ] <> [ [("|l4_x|", "1024.0"), ("|l4_m|", "16.0")] ] <> [[]] )
      rowsAre sout "    T  F " ("witnessed by 1 input" `isInfixOf`)
      rowsAre sout "    T  F " (\l -> not ("UNDECIDED" `isInfixOf` l))
      sout `shouldSatisfy` ("x = 1000, m = 1.5 gives" `isInfixOf`)
      code `shouldBe` ExitSuccess
    -- `step-bound-record-window.l4`: the numbers of a record input have a window each. `amount` is at least 20000, which no window up to 4200
    -- holds, so it is left free; `month` is held at 16, and the witness of that window is the answer.
    it "holds each number of a record input in a window of its own, and leaves free the one that has none" $ do
      let model months = sat ("((|l4_c| (l4C_Claim " <> months <> " 20000.0)))")
          month = "(|l4F_Claim#month| |l4_c|)"
          amount = "(|l4F_Claim#amount| |l4_c|)"
      (code, sout, asked) <- run "step-bound-record-window.l4" [] [("(<= " <> amount <> " ", stubUnsat), ("(<= " <> month <> " 16.0)", model "13.0"), monthBefore13] (model "6000.0")
      asked `shouldBe`
        ( [[], []] <> [ [(month, "16.0")] ] <> [ [(month, "16.0"), (amount, w)] | w <- ["16.0", "64.0", "256.0", "1024.0", "4096.0", "4200.0"] ] )
      rowsAre sout "    T  T " ("witnessed by 1 input; L4 answers TRUE" `isInfixOf`)
      sout `shouldSatisfy` ("c = Claim OF 13, 20000 gives TRUE (found by the solver" `isInfixOf`)
      code `shouldBe` ExitSuccess

  -- legalese/l4-ide#1173. The library's Date counts months by a rule that calls itself, about 2 steps for each month
  -- (measured 2026-12-22: `Date 1 1000 2020` takes 2084 steps, `Date 1 10000 2020` 20834 and `Date 1 3000 1` 6250), so a
  -- month of 3000 takes about 6250. The fixtures have a condition that mentions 3000, or 6000, so that the number before and after it are
  -- candidates for the month as well, and are run with `--max-steps 3000`, which those go over and the ordinary candidates
  -- (a month of 14 takes a few dozen) do not. All of it decided by Claude 2026-12-22, pending Meng's review.
  describe "a candidate input that takes more steps than the bound" $ do
    it "is not tried, with every candidate that holds the same value of an input, is counted in the report, and the decision is covered at leaf level" $ withZ3 $
      expectReport bin ExitSuccess ["coverage", "--all", "--max-steps", "3000", dir </> "step-bound-drop.l4"] (dir </> "expected/step-bound-drop.txt")
    it "is tried when --max-steps is none, and when --max-steps is more than it takes, and then nothing is counted" $ withZ3 $ do
      expectReport bin ExitSuccess ["coverage", "--all", "--max-steps", "none", dir </> "step-bound-drop.l4"] (dir </> "expected/step-bound-none.txt")
      expectReport bin ExitSuccess ["coverage", "--all", "--max-steps", "10000000", dir </> "step-bound-drop.l4"] (dir </> "expected/step-bound-none.txt")
    it "is not read as a condition that raises where the rung has a value, and the decision is read at rung level, with the reason, where a later condition may raise" $ withZ3 $ do
      Output code soutRaw _ <- runL4 bin ["coverage", "--all", "--max-steps", "3000", dir </> "step-bound-guard.l4"]
      let sout = filter (/= '\r') soutRaw
      sout `shouldSatisfy` ("AT RUNG LEVEL" `isInfixOf`)
      sout `shouldSatisfy` ("some candidate inputs went over the step bound (--max-steps), and a later condition of a rung may raise (it is more than literals, inputs, AND, OR, NOT, comparisons, PLUS, MINUS, TIMES, and DIVIDED BY a numeric literal other than 0), so the check that no condition raises where an earlier one decides it could not be made at them" `isInfixOf`)
      sout `shouldNotSatisfy` ("a condition inside a rung raises" `isInfixOf`)
      code `shouldBe` ExitFailure 3
    it "does not read a decision at rung level for the candidates it left out where no later condition of a rung may raise" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["coverage", "--all", "--max-steps", "3000", dir </> "step-bound-drop.l4"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("every decision at leaf level" `isInfixOf`)
      sout `shouldNotSatisfy` ("AT RUNG LEVEL" `isInfixOf`)
    it "reads a decision at rung level that has a call after its first condition when a candidate is left out, and not with the comparison of numbers last (a known, conservative limit)" $ withZ3 $ do
      Output code soutRaw _ <- runL4 bin ["coverage", "--all", "--max-steps", "3000", dir </> "step-bound-swapped.l4"]
      let sout = filter (/= '\r') soutRaw
      sout `shouldSatisfy` ("AT RUNG LEVEL" `isInfixOf`)
      sout `shouldSatisfy` ("a later condition of a rung may raise" `isInfixOf`)
      code `shouldBe` ExitFailure 3
    it "does not read a date range at rung level where no candidate is left out, though its second condition is a call" $ withZ3 $ do
      Output code soutRaw _ <- runL4 bin ["coverage", "--all", dir </> "step-bound-range.l4"]
      let sout = filter (/= '\r') soutRaw
      sout `shouldSatisfy` ("every decision at leaf level" `isInfixOf`)
      sout `shouldNotSatisfy` ("AT RUNG LEVEL" `isInfixOf`)
      sout `shouldNotSatisfy` ("not tried" `isInfixOf`)
      code `shouldBe` ExitSuccess
    it "does not claim a combination impossible that the decision answers at a candidate it left out, where a later condition raises (the rung level reads it)" $ withZ3 $ do
      Output code soutRaw _ <- runL4 bin ["coverage", "--all", "--max-steps", "3000", "--decision", "guard left out", dir </> "step-bound-hidden-guard.l4"]
      let sout = filter (/= '\r') soutRaw
      sout `shouldSatisfy` ("AT RUNG LEVEL" `isInfixOf`)
      sout `shouldNotSatisfy` ("proved impossible:" `isInfixOf`)
      code `shouldBe` ExitFailure 3
    it "leaves a witness whose answer goes over the bound out of its bucket, which stays witnessed by the others" $ withZ3 $ do
      Output code soutRaw _ <- runL4 bin ["coverage", "--all", "--max-steps", "3000", dir </> "step-bound-left-out.l4"]
      let sout = filter (/= '\r') soutRaw
          rowOf prefix = [ l | l <- lines sout, prefix `isPrefixOf` l ]
      -- the answer at -1 never ends; the bucket where n is not 0 is witnessed by 1, and is not made undecided by -1
      code `shouldBe` ExitSuccess
      length (rowOf "    F ") `shouldBe` 1
      rowOf "    F " `shouldSatisfy` all ("witnessed by 1 input; L4 answers 0" `isInfixOf`)
      sout `shouldNotSatisfy` ("UNDECIDED:" `isInfixOf`)
      -- a witness left out is not a candidate not tried
      sout `shouldNotSatisfy` ("not tried" `isInfixOf`)
    it "stops replaying the solver's witnesses after 8 evaluations of a search went over the bound, and leaves the rest undecided, not impossible" $ withZ3 $ do
      Output code soutRaw _ <- runL4 bin ["coverage", "--all", "--max-steps", "3000", dir </> "step-bound-replays.l4"]
      let sout = filter (/= '\r') soutRaw
          rowOf prefix = [ l | l <- lines sout, prefix `isPrefixOf` l ]
          heavy = rowOf "    T  T "
      code `shouldBe` ExitFailure 2
      length heavy `shouldBe` 16
      -- every combination that needs a heavy month is undecided; the first 8 were replayed (the bound in the reason), the rest were not
      heavy `shouldSatisfy` all ("UNDECIDED:" `isInfixOf`)
      length (filter ("UNDECIDED: not replayed: 8 evaluations of this decision went over the bound (--max-steps)" `isInfixOf`) heavy) `shouldBe` 8
      length (filter ("takes more than 3000 steps" `isInfixOf`) heavy) `shouldBe` 8
      -- and the combinations the solver says no input makes are still impossible, which costs no evaluation
      length (rowOf "    F  T ") `shouldBe` 16
      rowOf "    F  T " `shouldSatisfy` all ("proved impossible" `isInfixOf`)
    it "stops trying candidates after 8 evaluations of a search went over the bound, where a product of inputs hides the heavy pairs from the probe" $ withZ3 $ do
      Output code soutRaw _ <- runL4 bin ["coverage", "--all", "--max-steps", "3000", dir </> "step-bound-product.l4"]
      let sout = filter (/= '\r') soutRaw
      code `shouldBe` ExitFailure 2
      sout `shouldSatisfy` ("candidate inputs not tried, because evaluating them, or a value in them, took more than 3000 steps (--max-steps), or because 8 evaluations of its search already had" `isInfixOf`)
      sout `shouldSatisfy` ("every decision at leaf level" `isInfixOf`)
      sout `shouldSatisfy` ("UNDECIDED: not replayed: 8 evaluations of this decision went over the bound (--max-steps)" `isInfixOf`)
      sout `shouldNotSatisfy` ("so the check that no condition raises" `isInfixOf`)
    it "leaves a combination undecided, naming --max-steps, where the solver's witness for it takes more steps than the bound, and never calls it impossible" $ withZ3 $ do
      Output code soutRaw _ <- runL4 bin ["coverage", "--all", "--max-steps", "3000", dir </> "step-bound-witness.l4"]
      let sout = filter (/= '\r') soutRaw
          rowOf prefix = [ l | l <- lines sout, prefix `isPrefixOf` l ]
          reason = "UNDECIDED: the solver's witness for a combination takes more than 3000 steps to evaluate in L4 (--max-steps), so L4 did not confirm it"
      code `shouldBe` ExitFailure 2
      -- the two combinations that only the candidates over the bound realise: undecided, with the bound in the reason
      length (rowOf "    T  T  F ") `shouldBe` 1
      length (rowOf "    T  T  T ") `shouldBe` 1
      rowOf "    T  T " `shouldSatisfy` all (reason `isInfixOf`)
      -- the two impossible ones are the solver's own unsat: a month of 6000 or more is a date on or after the 13th month of year 1
      length (filter ("proved impossible: no input makes these conditions hold together" `isInfixOf`) (lines sout)) `shouldBe` 2
      rowOf "    F  T " `shouldSatisfy` all ("proved impossible" `isInfixOf`)
      sout `shouldSatisfy` ("2 proved impossible by" `isInfixOf`)
      sout `shouldSatisfy` ("UNDECIDED 2;" `isInfixOf`)
    -- MODULO is not on the list of conditions that cannot raise (round 9 of #1173, finding U1): `x MODULO 1` raises at a fractional x.
    it "reads a decision at rung level where a candidate is left out and a later condition is MODULO, which raises at a fractional number" $ withZ3 $ do
      Output code soutRaw _ <- runL4 bin ["coverage", "--all", "--max-steps", "3000", dir </> "step-bound-modulo.l4"]
      let sout = filter (/= '\r') soutRaw
      sout `shouldSatisfy` ("AT RUNG LEVEL" `isInfixOf`)
      sout `shouldSatisfy` ("a later condition of a rung may raise" `isInfixOf`)
      -- the leaf level said that combinations were impossible which the decision answers at (1501, 2.5)
      sout `shouldNotSatisfy` ("every decision at leaf level" `isInfixOf`)
      code `shouldBe` ExitFailure 3
    it "reads a decision at rung level where MODULO is the only later condition that may raise" $ withZ3 $ do
      Output code soutRaw _ <- runL4 bin ["coverage", "--all", "--max-steps", "3000", dir </> "step-bound-modulo-only.l4"]
      let sout = filter (/= '\r') soutRaw
      sout `shouldSatisfy` ("AT RUNG LEVEL" `isInfixOf`)
      sout `shouldSatisfy` ("a later condition of a rung may raise" `isInfixOf`)
      code `shouldBe` ExitFailure 3
    it "keeps a decision at leaf level where the only later condition is a division by a literal other than 0, and reads one at rung level where the divisor is a sum" $ withZ3 $ do
      Output code1 sout1 _ <- runL4 bin ["coverage", "--all", "--max-steps", "3000", "--decision", "halved", dir </> "step-bound-divided.l4"]
      sout1 `shouldSatisfy` ("every decision at leaf level" `isInfixOf`)
      sout1 `shouldNotSatisfy` ("AT RUNG LEVEL" `isInfixOf`)
      code1 `shouldBe` ExitSuccess
      Output code2 sout2 _ <- runL4 bin ["coverage", "--all", "--max-steps", "3000", "--decision", "halved by a sum", dir </> "step-bound-divided.l4"]
      sout2 `shouldSatisfy` ("AT RUNG LEVEL" `isInfixOf`)
      code2 `shouldBe` ExitFailure 3
    -- A witness whose answer was left out is said in the row (round 9, finding W1), whether or not a candidate was left out.
    it "says in the row, the decision and the coverage line that the witnesses whose answer went over the bound were left out, where no candidate was and no budget was spent" $ withZ3 $ do
      Output code soutRaw _ <- runL4 bin ["coverage", "--all", "--max-steps", "3000", "--decision", "fee", dir </> "step-bound-answers-vary.l4"]
      let sout = filter (/= '\r') soutRaw
          rowOf prefix = [ l | l <- lines sout, prefix `isPrefixOf` l ]
          heavyRows = [ l | l <- rowOf "    T ", "witnessed by" `isInfixOf` l ]
          clause = "whose answer was not worked out (--max-steps)"
      code `shouldBe` ExitSuccess
      length heavyRows `shouldBe` 3
      heavyRows `shouldSatisfy` all ("L4 answers 9, and " `isInfixOf`)
      heavyRows `shouldSatisfy` all (clause `isInfixOf`)
      -- the rows whose witnesses were all worked out say nothing of it
      [ l | l <- rowOf "    F ", "witnessed by" `isInfixOf` l ] `shouldSatisfy` all (not . ("not worked out" `isInfixOf`))
      -- the decision and the coverage line say it once each, naming the flag
      length [ l | l <- lines sout, "Inputs left out of witnessed buckets: L4's answer at them was not worked out" `isInfixOf` l, "(it took more than 3000 steps" `isInfixOf` l, "--max-steps" `isInfixOf` l ] `shouldBe` 1
      sout `shouldSatisfy` ("; 16 inputs left out of witnessed buckets, answers not worked out (--max-steps)" `isInfixOf`)
      -- no candidate was left out and no budget was spent
      sout `shouldNotSatisfy` ("not tried" `isInfixOf`)
      sout `shouldNotSatisfy` ("evaluations" `isInfixOf`)
    it "says it in the JSON, as a count in the bucket, the decision and the report, only where a witness was left out" $ withZ3 $ do
      Output _ with _ <- runL4 bin ["coverage", "--all", "--json", "--max-steps", "3000", "--decision", "fee", dir </> "step-bound-answers-vary.l4"]
      Output _ without _ <- runL4 bin ["coverage", "--all", "--json", "--max-steps", "none", "--decision", "fee", dir </> "step-bound-answers-vary.l4"]
      let top s = case Aeson.decode (BSL8.pack s) of
            Just (Aeson.Object o) -> o
            _ -> error ("not a JSON object: " <> take 200 s)
          decision o = case KM.lookup (Key.fromString "decisions") o of
            Just (Aeson.Array ds) | (Aeson.Object d : _) <- toList ds -> d
            _ -> error "no decision"
          buckets o = case KM.lookup (Key.fromString "buckets") (decision o) of
            Just (Aeson.Array bs) -> [ b | Aeson.Object b <- toList bs ]
            _ -> error "no buckets"
          leftOut o = case KM.lookup (Key.fromString "witnessesLeftOut") o of
            Just (Aeson.Number n) -> Just (round n :: Int)
            _ -> Nothing
      leftOut (top with) `shouldBe` Just 16
      leftOut (decision (top with)) `shouldBe` Just 16
      sum [ n | Just n <- map leftOut (buckets (top with)) ] `shouldBe` 16
      length [ () | Just _ <- map leftOut (buckets (top with)) ] `shouldBe` 3
      leftOut (top without) `shouldBe` Nothing
      leftOut (decision (top without)) `shouldBe` Nothing
      [ () | Just _ <- map leftOut (buckets (top without)) ] `shouldBe` []
      -- the bound is said at the top where a witness was left out, and no count of the search was spent by the answers
      KM.lookup (Key.fromString "stepLimit") (top with) `shouldBe` Just (Aeson.Number 3000)
      KM.lookup (Key.fromString "candidatesNotTried") (top with) `shouldBe` Nothing
      KM.lookup (Key.fromString "stopBudgetSpent") (decision (top with)) `shouldBe` Nothing
      KM.lookup (Key.fromString "probeBudgetSpent") (decision (top with)) `shouldBe` Nothing
    -- The answers have their own count (round 9, finding W2).
    it "counts the answers that go over the bound apart from the evaluations that try candidates, so that the combinations whose answers are cheap are all witnessed" $ withZ3 $ do
      Output code soutRaw _ <- runL4 bin ["coverage", "--all", "--max-steps", "3000", "--decision", "fee", dir </> "step-bound-answers-budget.l4"]
      let sout = filter (/= '\r') soutRaw
          rowOf prefix = [ l | l <- lines sout, prefix `isPrefixOf` l ]
          light = [ l | l <- rowOf "    F ", length (words l) > 5 ]
          heavy = [ l | l <- rowOf "    T ", length (words l) > 5 ]
      code `shouldBe` ExitFailure 2
      length light `shouldBe` 16
      light `shouldSatisfy` all ("witnessed by" `isInfixOf`)
      -- every witness of the others goes over the bound: undecided, and that is what the reason says
      length heavy `shouldBe` 16
      heavy `shouldSatisfy` all ("UNDECIDED:" `isInfixOf`)
      heavy `shouldSatisfy` all ("takes more than 3000 steps to work out" `isInfixOf`)
      -- and the row says that every witness of it went over, where every one was worked out (or that there was only one)
      heavy `shouldSatisfy` any ("L4's answer at every one of its 8 witnesses takes more than 3000 steps to work out (--max-steps)" `isInfixOf`)
      heavy `shouldSatisfy` any ("L4's answer at its only witness takes more than 3000 steps to work out (--max-steps)" `isInfixOf`)
      -- the three that every one of whose 3 witnesses goes over, and the two of 8, say so: the answer at a witness that the solver gave again in a
      -- window is not counted again in the 40 (decided by Claude 2026-12-30, pending Meng's review), which used to leave them saying that some were not worked out
      length (filter ("L4's answer at every one of its 3 witnesses takes more than 3000 steps to work out (--max-steps)" `isInfixOf`) heavy) `shouldBe` 3
      length (filter ("L4's answer at every one of its 8 witnesses takes more than 3000 steps to work out (--max-steps)" `isInfixOf`) heavy) `shouldBe` 2
      -- no light combination is left to a budget that the answers used up
      sout `shouldNotSatisfy` ("not replayed" `isInfixOf`)
    -- `step-bound-answers-windowed.l4`: no stub, so that it is the real solver's witnesses that ask for a window (on the machines whose solver chooses
    -- one that goes over the bound; on the others the first witnesses are used up as they were, and the report is the same).
    it "does not spend the answers' count again on the answer at a witness that the solver gave again in a window" $ withZ3 $ do
      Output code soutRaw _ <- runL4 bin ["coverage", "--all", "--max-steps", "3000", dir </> "step-bound-answers-windowed.l4"]
      let sout = filter (/= '\r') soutRaw
          rows = [ l | l <- lines sout, "    F  F  F  F  F  F " `isPrefixOf` l ]
      code `shouldBe` ExitFailure 2
      -- the combination where all are false is realised by the solver, and its answer is within the bound at the month that the window gives
      length rows `shouldBe` 1
      rows `shouldSatisfy` all ("witnessed by 1 input" `isInfixOf`)
      -- 32 of the 64 are witnessed, and 32 undecided with every answer over the bound, as they are where no window is asked for
      sout `shouldSatisfy` ("32 witnessed by 249 inputs, at most 8 per bucket" `isInfixOf`)
      sout `shouldSatisfy` ("UNDECIDED 32" `isInfixOf`)
      sout `shouldNotSatisfy` ("not worked out: 40 answers" `isInfixOf`)
    -- The probe has its own count (round 9, finding C1).
    it "looks for the values that go over the bound up to a cap of its own, so that nine of them in one input do not leave every candidate untried" $ withZ3 $ do
      Output code soutRaw _ <- runL4 bin ["coverage", "--all", "--max-steps", "3000", dir </> "step-bound-tiers.l4"]
      let sout = filter (/= '\r') soutRaw
          witnessed = [ l | l <- lines sout, "witnessed by" `isInfixOf` l, "    " `isPrefixOf` l ]
      -- the combinations that a month of 3000 or less realises: x at most 0 or at least 1, the date before or after the 13th month
      length witnessed `shouldBe` 4
      code `shouldBe` ExitFailure 2
      sout `shouldNotSatisfy` ("not replayed" `isInfixOf`)
      sout `shouldNotSatisfy` ("evaluations" `isInfixOf`)
    it "does not try the values that its cap kept it from looking at, counts them with the candidates not tried, and says why" $ withZ3 $ do
      Output code soutRaw _ <- runL4 bin ["coverage", "--all", "--max-steps", "3000", dir </> "step-bound-tiers-many.l4"]
      let sout = filter (/= '\r') soutRaw
      -- the light months that the probe had found before its cap were tried, and realise buckets
      sout `shouldSatisfy` ("witnessed by" `isInfixOf`)
      sout `shouldSatisfy` ("the search for the values that go over the bound had already found 16, and did not look at a value in them" `isInfixOf`)
      -- none was left out for the budget of the search, which these evaluations did not use
      sout `shouldNotSatisfy` ("evaluations of its search already had" `isInfixOf`)
      sout `shouldSatisfy` ("every decision at leaf level" `isInfixOf`)
      code `shouldBe` ExitSuccess
    it "says in the JSON that the probe's count was spent, with the candidates not tried, and that the search's count was spent, only where each was" $ withZ3 $ do
      Output _ probe _ <- runL4 bin ["coverage", "--all", "--json", "--max-steps", "3000", dir </> "step-bound-tiers-many.l4"]
      Output _ search _ <- runL4 bin ["coverage", "--all", "--json", "--max-steps", "3000", dir </> "step-bound-product.l4"]
      let top s = case Aeson.decode (BSL8.pack s) of
            Just (Aeson.Object o) -> o
            _ -> error ("not a JSON object: " <> take 200 s)
          decision o = case KM.lookup (Key.fromString "decisions") o of
            Just (Aeson.Array ds) | (Aeson.Object d : _) <- toList ds -> d
            _ -> error "no decision"
          key k o = KM.lookup (Key.fromString k) o
      -- the probe's count was spent and the search's was not
      key "probeBudgetSpent" (decision (top probe)) `shouldBe` Just (Aeson.Bool True)
      key "stopBudgetSpent" (decision (top probe)) `shouldBe` Nothing
      key "candidatesNotTried" (decision (top probe)) `shouldBe` Just (Aeson.Number 1080)
      key "candidatesNotTried" (top probe) `shouldBe` Just (Aeson.Number 1080)
      key "stepLimit" (top probe) `shouldBe` Just (Aeson.Number 3000)
      -- the search's count was spent and the probe's was not (a product of inputs gives the probe nothing to find)
      key "stopBudgetSpent" (decision (top search)) `shouldBe` Just (Aeson.Bool True)
      key "probeBudgetSpent" (decision (top search)) `shouldBe` Nothing
    it "is said in the JSON, as a count in the decision and in the report, only where there is one" $ withZ3 $ do
      Output _ withDrop _ <- runL4 bin ["coverage", "--all", "--json", "--max-steps", "3000", dir </> "step-bound-drop.l4"]
      Output _ without _ <- runL4 bin ["coverage", "--all", "--json", "--max-steps", "none", dir </> "step-bound-drop.l4"]
      let top s = case Aeson.decode (BSL8.pack s) of
            Just (Aeson.Object o) -> o
            _ -> error ("not a JSON object: " <> take 200 s)
          decision o = case KM.lookup (Key.fromString "decisions") o of
            Just (Aeson.Array ds) | (Aeson.Object d : _) <- toList ds -> d
            _ -> error "no decision"
          count o = case KM.lookup (Key.fromString "candidatesNotTried") o of
            Just (Aeson.Number n) -> Just (round n :: Int)
            _ -> Nothing
      count (top withDrop) `shouldBe` Just 27
      count (decision (top withDrop)) `shouldBe` Just 27
      KM.lookup (Key.fromString "stepLimit") (top withDrop) `shouldBe` Just (Aeson.Number 3000)
      count (top without) `shouldBe` Nothing
      count (decision (top without)) `shouldBe` Nothing
      KM.lookup (Key.fromString "stepLimit") (top without) `shouldBe` Nothing
    it "is bounded by default, at 100000 steps, so that a decision that needs one runs, and says so, with no flag" $ withZ3 $ do
      Output code soutRaw _ <- runL4 bin ["coverage", "--all", dir </> "step-bound-default.l4"]
      let sout = filter (/= '\r') soutRaw
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("27 candidate inputs not tried, because evaluating them, or a value in them, took more than 100000 steps (--max-steps)" `isInfixOf`)
      sout `shouldSatisfy` ("every decision at leaf level" `isInfixOf`)
    it "gives l4 coverage its own default in --help, and leaves l4 run's alone" $ do
      Output _ coverageHelp _ <- runL4 bin ["coverage", "--help"]
      Output _ runHelp _ <- runL4 bin ["run", "--help"]
      unwords (words coverageHelp) `shouldSatisfy` ("(default 100000; none: no limit)" `isInfixOf`)
      unwords (words runHelp) `shouldSatisfy` ("(default 10000000, and 100000 for one that collects a trace" `isInfixOf`)
    it "says in --help that --eval-timeout and --max-eval-memory-mb limit one evaluation and not a run's total, and that a witnessed bucket's row says how many witnesses were left out" $ do
      Output _ coverageHelp _ <- runL4 bin ["coverage", "--help"]
      let h = unwords (words coverageHelp)
      h `shouldSatisfy` ("not a run's total: --eval-timeout and --max-eval-memory-mb limit one evaluation." `isInfixOf`)
      h `shouldSatisfy` ("and a witnessed bucket's row says how many were." `isInfixOf`)
    it "does not change what a stop that has no candidate to leave out does: the decision is NOT COVERED, and the run stops" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["coverage", "--all", "--max-eval-memory-mb", "1", dir </> "step-bound-drop.l4"]
      code `shouldBe` ExitFailure 1
      sout `shouldSatisfy` ("NOT COVERED: the evaluator stopped at a limit at an input it tried" `isInfixOf`)
      sout `shouldSatisfy` ("(--max-eval-memory-mb)" `isInfixOf`)

  describe "against the evaluator" $ do
    -- Cost, measured 2026-12-20 on nye with z3 4.16.0 at a load of about 3: see the specification, the amendment of 2026-12-20.
    it "reports no bucket proved impossible that an input realises, and each witness realises its own bucket" $ withZ3 $
      withSystemTempDirectory "l4-coverage-day-numbers" \tmp -> do
        counts <- mapM (checkCase bin tmp) cases
        -- what was measured, so that a run says how much it put to the evaluator
        putStrLn $ "    (" <> show (length counts) <> " decisions, " <> show (sum [ b | (b, _, _, _) <- counts ]) <> " buckets: "
          <> show (sum [ w | (_, w, _, _) <- counts ]) <> " witnessed, " <> show (sum [ i | (_, _, i, _) <- counts ])
          <> " proved impossible; " <> show (sum [ e | (_, _, _, e) <- counts ]) <> " witnesses re-evaluated)"

----------------------------------------------------------------------------
-- The decisions
----------------------------------------------------------------------------

data Ty = TDate | TNum
  deriving stock (Eq)

-- | What the evaluator is put to.
data Sweep
  = Dates [(Integer, Integer)]
    -- ^ every date of these years (from, to)
  | Numbers [(Integer, Integer, Bool)]
    -- ^ @n@ from the first number, the second number of steps on, in halves where the flag is set
  | DateAndDays [(Integer, Integer, Integer)]
    -- ^ each of these dates (day, month, year) and every whole number of days from -400 to 400
  | DateAndMonths [(Integer, Integer, Integer)]
    -- ^ each of these dates and every number of months from -30 to 30 in halves
  | TwoDates [(Integer, Integer, Integer)]
    -- ^ every pair of these dates

-- | A decision of these inputs, whose conditions are these, one to a line.
data Case = Case
  { caseName :: String
  , caseInputs :: [(String, Ty)]
  , caseLeaves :: [String]
  , caseSweep :: Sweep
  , caseBranch :: Bool
  , caseHeader :: [String]
    -- ^ definitions of the file that the conditions call (the file imports @daydate@ and has these after it)
  }

-- | The years put to the evaluator: year 0 and the years before it that matter, the years about the leap days and
-- centuries the conditions tell apart, and a few others (as the differential test of dates has them).
sweptYears :: [(Integer, Integer)]
sweptYears = [(-4, 4), (1596, 1604), (1896, 1904), (1996, 2004), (2010, 2015), (2020, 2020), (2022, 2026), (2096, 2100)]

-- | Dates about the places where a calendar can be wrong: the leap days, the first of March, the 28th of February, the
-- ends of years, in years about 1900, 2000 and 2100, year 0 and the years before it.
anchorDates :: [(Integer, Integer, Integer)]
anchorDates =
  [ (d, m, y)
  | y <- [-4, -1, 0, 1900, 1999, 2000, 2100]
  , (d, m) <- [(1, 1), (28, 2), (1, 3), (31, 12)] <> [ (29, 2) | leap y ] ]
 where
  leap y = (y `mod` 4 == 0 && y `mod` 100 /= 0) || y `mod` 400 == 0

-- | The day number the evaluator gives a date: @DATE_SERIAL@ counts 1 January 1970 as 719527.
serial :: Integer -> Integer -> Integer -> Integer
serial y m d = era * 146097 + doe - 719468 + 719527
 where
  y' = if m <= 2 then y - 1 else y
  era = y' `div` 400
  yoe = y' - era * 400
  doy = (153 * (if m > 2 then m - 3 else m + 9) + 2) `div` 5 + d - 1
  doe = yoe * 365 + yoe `div` 4 - yoe `div` 100 + doy

-- | Day numbers about these dates, a run of 601 in halves for a NUMBER read as a day number.
serialRanges :: [(Integer, Integer, Bool)]
serialRanges = [ (serial y m d - 300, 1200, True) | (y, m, d) <- [(2000, 2, 29), (1900, 3, 1), (2100, 3, 1), (-1, 12, 31), (1, 1, 1)] ]

cases :: [Case]
cases =
  [ one "serial of 1 March 2100" [ "DATE_SERIAL d EQUALS " <> show (serial 2100 3 1), "DATE_DAY d EQUALS 1", "DATE_MONTH d EQUALS 3" ]
  -- no candidate is the 1st of March of 1600, a leap century, so only the solver can find the one date of that bucket
  , one "serial of 1 March 1600" [ "DATE_SERIAL d EQUALS " <> show (serial 1600 3 1), "DATE_DAY d EQUALS 1", "DATE_MONTH d EQUALS 3" ]
  , one "leap day 1900, by day number" [ "DATE_SERIAL d AT LEAST " <> show (serial 1900 3 1), "DATE_SERIAL d AT MOST " <> show (serial 1900 2 28), "DATE_DAY d EQUALS 29" ]
  , one "the day after 28 February 1900" [ "DATE_MONTH (d PLUS 1) EQUALS 3", "DATE_DAY d EQUALS 28", "DATE_YEAR d EQUALS 1900" ]
  , one "366 days after" [ "DATE_YEAR (d PLUS 366) EQUALS DATE_YEAR d PLUS 1", "DATE_MONTH d EQUALS 3", "DATE_DAY d EQUALS 1", "DATE_MONTH d EQUALS 2" ]
  , one "two ways to compare, and a day number" [ "d AT LEAST DATE_FROM_DMY 1 1 2020", "DATE_SERIAL d AT LEAST DATE_SERIAL (DATE_FROM_DMY 1 6 2020)", "DATE_YEAR d EQUALS 2020", "DATE_SERIAL d MODULO 7 EQUALS 0" ]
  , one "the days since 2000" [ "d MINUS DATE_FROM_DMY 1 1 2000 EQUALS 365", "d MINUS DATE_FROM_DMY 1 1 2000 AT LEAST 366", "DATE_YEAR d EQUALS 2001" ]
  , Case "the day after, as a BRANCH" [("d", TDate)] [ "DATE_MONTH (d PLUS 1) EQUALS 3", "DATE_DAY d EQUALS 28", "DATE_YEAR d EQUALS 1900" ] (Dates sweptYears) True []
  , Case "a date from a day number, 1900" [("n", TNum)] [ "DATE_DAY (DATE_FROM_SERIAL n) EQUALS 29", "DATE_MONTH (DATE_FROM_SERIAL n) EQUALS 2", "DATE_YEAR (DATE_FROM_SERIAL n) EQUALS 1900" ] (Numbers serialRanges) False []
  , Case "a date from a day number, order" [("n", TNum)] [ "DATE_FROM_SERIAL n AT LEAST DATE_FROM_DMY 1 3 1900", "DATE_FROM_SERIAL n AT MOST DATE_FROM_DMY 29 2 2000", "DATE_YEAR (DATE_FROM_SERIAL n) EQUALS 1900" ] (Numbers serialRanges) False []
  , Case "the library's Date at a month" [("n", TNum)] [ "DATE_YEAR (Date 1 n 2020) EQUALS 2021", "DATE_MONTH (Date 1 n 2020) EQUALS 1", "n AT LEAST 13", "n LESS THAN 1" ] (Numbers [(-100, 800, True)]) False []
  , Case "the library's Date at a day, 1900" [("n", TNum)] [ "DATE_MONTH (Date n 2 1900) EQUALS 3", "DATE_DAY (Date n 2 1900) EQUALS 1", "n EQUALS 29", "n AT LEAST 30" ] (Numbers [(-60, 480, True)]) False []
  , Case "some days after, in February 2100" [("d", TDate), ("n", TNum)] [ "DATE_MONTH (d PLUS n) EQUALS 2", "DATE_DAY (d PLUS n) EQUALS 29", "DATE_YEAR (d PLUS n) EQUALS 2100", "n AT LEAST 0" ] (DateAndDays anchorDates) False []
  , Case "some days after, in order" [("d", TDate), ("n", TNum)] [ "d PLUS n AT LEAST DATE_FROM_DMY 1 3 2000", "d AT LEAST DATE_FROM_DMY 1 1 2000", "n AT LEAST 31", "n LESS THAN 0" ] (DateAndDays anchorDates) False []
  , Case "months added, clamped" [("d", TDate), ("n", TNum)] [ "DATE_MONTH (`add months` d n) EQUALS 2", "DATE_DAY (`add months` d n) EQUALS 29", "DATE_DAY (`add months` d n) EQUALS 28", "DATE_DAY d AT LEAST 29" ] (DateAndMonths [ (d, m, y) | y <- [-4, 1900, 2000, 2024], (d, m) <- [(29, 1), (31, 1), (31, 3), (31, 12), (28, 2)] ]) False []
  , Case "the days between two dates" [("d", TDate), ("e", TDate)] [ "d MINUS e EQUALS 366", "d MINUS e EQUALS 365", "d AT LEAST e", "DATE_YEAR d EQUALS DATE_YEAR e PLUS 1" ] (TwoDates anchorDates) False []
  -- a day number read inside a rule's local, with a text in a condition (a text is inert, and an AND's is TRUE and an OR's FALSE), and in a record
  , Case "a month on, through a local" [("d", TDate)]
      [ "DATE_MONTH (`a month on` d) EQUALS 3", "DATE_MONTH d EQUALS 2", "DATE_DAY d AT LEAST 29", "DATE_YEAR (`a month on` d) EQUALS DATE_YEAR d" ]
      (Dates sweptYears) False
      [ "GIVEN d IS A DATE", "GIVETH A DATE", "`a month on` d MEANS later", "  WHERE", "    later MEANS d PLUS 31", "" ]
  , Case "a seventh day, with a text" [("d", TDate)]
      [ "`on a seventh day, noted` d", "`not on a seventh day, noted` d", "DATE_DAY d EQUALS 1", "DATE_MONTH d EQUALS 1" ]
      (Dates sweptYears) False
      [ "GIVEN d IS A DATE", "GIVETH A BOOLEAN", "`on a seventh day, noted` d MEANS DATE_SERIAL d MODULO 7 EQUALS 0 AND \"a note\"", ""
      , "GIVEN d IS A DATE", "GIVETH A BOOLEAN", "`not on a seventh day, noted` d MEANS NOT (DATE_SERIAL d MODULO 7 EQUALS 0 OR \"a note\")", "" ]
  , Case "a stay, in a record" [("d", TDate), ("n", TNum)]
      [ "DATE_MONTH (finish OF (`a stay` d n)) EQUALS 2", "DATE_DAY (finish OF (`a stay` d n)) EQUALS 29", "(finish OF (`a stay` d n)) MINUS (start OF (`a stay` d n)) AT LEAST 366", "n AT LEAST 0" ]
      (DateAndDays anchorDates) False
      [ "DECLARE Stay HAS", "  start IS A DATE", "  finish IS A DATE", ""
      , "GIVEN d IS A DATE", "      n IS A NUMBER", "GIVETH A Stay", "`a stay` d n MEANS Stay WITH start IS d, finish IS d PLUS n", "" ]
  ]
 where
  one name leaves = Case name [("d", TDate)] leaves (Dates sweptYears) False []

-- | The decision, and the line of each condition in it.
decisionText :: Case -> (String, [Int])
decisionText c = (unlines ls, lineOf)
 where
  header =
    [ "IMPORT daydate", "" ]
    <> concatMap (\h -> [h]) c.caseHeader
    <> [ (if i == 0 then "GIVEN " else "      ") <> nm <> " IS A " <> (if ty == TDate then "DATE" else "NUMBER") | (i, (nm, ty)) <- zip [0 :: Int ..] c.caseInputs ]
    <> [ "GIVETH A " <> (if c.caseBranch then "NUMBER" else "BOOLEAN"), "`" <> c.caseName <> "` " <> unwords (map fst c.caseInputs) <> " MEANS" ]
  body
    | c.caseBranch = ["  BRANCH"] <> [ "    IF " <> t <> " THEN " <> show i | (i, t) <- zip [1 :: Int ..] c.caseLeaves ] <> ["    OTHERWISE 0"]
    | otherwise = [ (if i == 0 then "  " else "  AND ") <> t | (i, t) <- zip [0 :: Int ..] c.caseLeaves ]
  ls = header <> body
  lineOf = [ length header + (if c.caseBranch then 1 else 0) + i | i <- [1 .. length c.caseLeaves] ]

-- | A number, or a date, an input is given at a witness.
data Val = VDate (Integer, Integer, Integer) | VNum String

-- | The evaluator's side: the same conditions, as the bits of one number, folded over a sample of the inputs (a bit set of
-- the vectors seen), and the same number at each witness. The number of evaluations that fold is returned with the text.
oracleText :: Case -> [[Val]] -> (String, Int)
oracleText c witnesses = (unlines (prelude <> map ("#EVAL " <>) evals <> map witness witnesses), length evals)
 where
  names = unwords (map fst c.caseInputs)
  prelude =
    [ "IMPORT prelude", "IMPORT daydate", "" ]
    <> c.caseHeader
    <> [ (if i == 0 then "GIVEN " else "      ") <> nm <> " IS A " <> (if ty == TDate then "DATE" else "NUMBER") | (i, (nm, ty)) <- zip [0 :: Int ..] c.caseInputs ]
    <> [ "GIVETH A NUMBER", "`mask` " <> names <> " MEANS" ]
    <> [ (if i == 0 then "  " else "  PLUS ") <> show (2 ^ i :: Int) <> " TIMES (IF " <> t <> " THEN 1 ELSE 0)" | (i, t) <- zip [0 :: Int ..] c.caseLeaves ]
    <> [ ""
       , "GIVEN acc IS A NUMBER"
       , "      k IS A NUMBER"
       , "GIVETH A NUMBER"
       , "`add mask` acc k MEANS"
       , "  IF (FLOOR (acc DIVIDED BY EXPONENT 2 k)) MODULO 2 EQUALS 1 THEN acc ELSE acc PLUS EXPONENT 2 k"
       , "" ]
    <> sweepPrelude
  (sweepPrelude, evals) = case c.caseSweep of
    Dates years ->
      ( [ "GIVEN y IS A NUMBER"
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
      , [ "foldl `year sweep` 0 (range " <> number lo <> " " <> number hi <> ")" | (lo, hi) <- years ] )
    Numbers ranges ->
      ( []
      , [ "foldl (GIVEN acc, k YIELD `add mask` acc (`mask` (" <> number lo <> " PLUS k TIMES " <> (if halves then "0.5" else "1") <> "))) 0 (range 0 " <> show count <> ")"
        | (lo, count, halves) <- ranges ] )
    DateAndDays anchors ->
      ( [ "GIVEN acc IS A NUMBER"
        , "      a IS A DATE"
        , "GIVETH A NUMBER"
        , "`anchor sweep` acc a MEANS"
        , "  foldl (GIVEN acc2, k YIELD `add mask` acc2 (`mask` a (k MINUS 400))) acc (range 0 800)"
        , "" ]
      , [ "foldl `anchor sweep` 0 (LIST " <> intercalate ", " (map dateLit chunk) <> ")" | chunk <- chunksOf 40 anchors ] )
    DateAndMonths anchors ->
      ( [ "GIVEN acc IS A NUMBER"
        , "      a IS A DATE"
        , "GIVETH A NUMBER"
        , "`anchor sweep` acc a MEANS"
        , "  foldl (GIVEN acc2, k YIELD `add mask` acc2 (`mask` a ((k TIMES 0.5) MINUS 30))) acc (range 0 120)"
        , "" ]
      , [ "foldl `anchor sweep` 0 (LIST " <> intercalate ", " (map dateLit chunk) <> ")" | chunk <- chunksOf 40 anchors ] )
    TwoDates anchors ->
      ( [ "GIVEN acc IS A NUMBER"
        , "      a IS A DATE"
        , "GIVETH A NUMBER"
        , "`row` acc a MEANS"
        , "  foldl (GIVEN acc2, b YIELD `add mask` acc2 (`mask` a b)) acc (LIST " <> intercalate ", " (map dateLit anchors) <> ")"
        , "" ]
      , [ "foldl `row` 0 (LIST " <> intercalate ", " (map dateLit chunk) <> ")" | chunk <- chunksOf 10 anchors ] )
  witness vals = "#EVAL `mask` " <> unwords [ case v of VDate d -> "(" <> dateLit d <> ")"; VNum s -> numberS s | v <- vals ]
  dateLit (d, m, y) = "DATE_FROM_DMY " <> unwords (map number [d, m, y])
  number n
    | n < 0 = "(0 MINUS " <> show (negate n) <> ")"
    | otherwise = show n
  numberS s = case s of
    '-' : rest -> "(0 MINUS " <> rest <> ")"
    _ -> s
  chunksOf n xs = case splitAt n xs of
    (a, []) -> [a | not (null a)]
    (a, rest) -> a : chunksOf n rest

----------------------------------------------------------------------------
-- The check
----------------------------------------------------------------------------

-- | Check a decision; its number of buckets, of buckets witnessed, of buckets proved impossible and of witnesses re-evaluated.
checkCase :: FilePath -> FilePath -> Case -> IO (Int, Int, Int, Int)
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
        [ (sum [ 2 ^ i | (i, True) <- zip [0 :: Int ..] (boolsAt "assignment" b) ], statusOf b, witnessesOf c b)
        | Aeson.Object b <- arrayAt "buckets" (Aeson.Object decision) ]
      witnesses = concat [ ws | (_, "witnessed", ws) <- buckets ]
  (c.caseName, length buckets) `shouldBe` (c.caseName, 2 ^ n)
  let (oracle, nsweep) = oracleText c witnesses
  writeFile oracleFile oracle
  Output _ sout' serr' <- runL4 bin ["run", oracleFile]
  let results = [ read (trim r) :: Integer | (a, r) <- zip (lines (sout' <> serr')) (drop 1 (lines (sout' <> serr'))), trim a == "Result:" ]
  (c.caseName, length results) `shouldBe` (c.caseName, nsweep + length witnesses)
  let realisedBits = foldr (.|.) 0 (take nsweep results)
      realised = [ k | k <- [0 .. 2 ^ n - 1], testBit realisedBits k ]
  -- no bucket reported proved impossible is one that an input realises
  (c.caseName, [ k | (k, s, _) <- buckets, s == "proved impossible", k `elem` realised ]) `shouldBe` (c.caseName, [] :: [Int])
  -- and every bucket is witnessed or proved impossible
  (c.caseName, [ (k, s) | (k, s, _) <- buckets, s `notElem` ["witnessed", "proved impossible"] ]) `shouldBe` (c.caseName, [])
  -- every combination that an input realises is a bucket reported witnessed
  (c.caseName, [ k | k <- realised, not (any (\(k', s, _) -> k' == k && s == "witnessed") buckets) ]) `shouldBe` (c.caseName, [])
  -- at each witness, the evaluator reads the conditions as the combination of the bucket says
  let atWitnesses = drop nsweep results
      expectedAtWitnesses = concat [ replicate (length ws) (toInteger k) | (k, "witnessed", ws) <- buckets ]
  (c.caseName, atWitnesses) `shouldBe` (c.caseName, expectedAtWitnesses)
  pure (length buckets, length [ () | (_, "witnessed", _) <- buckets ], length [ () | (_, "proved impossible", _) <- buckets ], length witnesses)
 where
  safe ch = if ch `elem` (" -,'" :: String) then '_' else ch
  trim = reverse . dropWhile isSpace . reverse . dropWhile isSpace
  lineOfRange r = case break (== ':') r of
    (_, ':' : rest) -> read (takeWhile (/= ':') rest)
    _ -> -1 :: Int

-- | The inputs of each witness of a bucket: a date as @DATE_FROM_DMY OF d, m, y@, a number as it is written.
witnessesOf :: Case -> KM.KeyMap Aeson.Value -> [[Val]]
witnessesOf c b =
  [ vals
  | Aeson.Object w <- arrayAt "witnesses" (Aeson.Object b)
  , Just (Aeson.Object ins) <- [KM.lookup "inputs" w]
  , Just vals <- [mapM (\(nm, ty) -> case KM.lookup (Key.fromString nm) ins of
                           Just (Aeson.String t) -> readVal ty (T.unpack t)
                           _ -> Nothing) c.caseInputs] ]
 where
  readVal TDate t
    | Just rest <- stripPrefix' "DATE_FROM_DMY OF " t
    , [d, m, y] <- splitOn ", " rest = Just (VDate (read d, read m, read y))
    | otherwise = Nothing
  readVal TNum t
    | not (null t), all (`elem` ("-.0123456789" :: String)) t = Just (VNum t)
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

-- | The windows of each question that a stub solver was asked, in order: the number (the term that reads it, as written: `|l4_m|`
-- for an input, `(|l4F_Claim#month| |l4_c|)` for a field of a record) and the width, as written.
windowsOf :: String -> [[(String, String)]]
windowsOf = go [] . lines
 where
  go acc = \case
    [] -> []
    l : rest
      | l == "(check-sat)" -> reverse acc : go [] rest
      | Just w <- window l -> go (w : acc) rest
      | otherwise -> go acc rest
  window l = do
    r <- stripPrefix "(assert (and (<= (- " l
    let (width, closing) = break (== ')') r
        (term, _) = T.breakOn (T.pack ") (<= ") (T.pack (drop 2 closing))
    pure (T.unpack term, width)
