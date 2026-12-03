-- | Black-box tests for the analysis commands: @l4 prove@, @l4 verify@ and
-- @l4 coverage@.
--
-- The assertions are on what a report claims (verdicts, exit statuses,
-- counterexample values, which solver answered, which findings at which
-- sites, the buckets of a decision and their witnesses), read from the JSON
-- report where it carries them and from targeted lines of the text report
-- where it does not. They are never on a solver's own wording, which differs
-- between versions.
--
-- Every test that needs z3 goes through 'withZ3': without one it is reported
-- PENDING, never passed; with @Z3_CHECK_REQUIRED=1@ a missing z3 fails it.
-- The second-solver tests run stub solvers, shell scripts this suite writes,
-- so that what each solver answers is fixed whatever is installed; they are
-- POSIX-only. The tests that need a real cvc5 go through 'withCvc5'.
module Analysis (Runner, spec, fixtures) where

import Control.Concurrent (forkIO, killThread)
import Control.Concurrent.MVar (newEmptyMVar, putMVar, takeMVar)
import Control.Exception (onException)
import Control.Monad (forM_, unless)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as BSL
import Data.Aeson (Value (..), eitherDecode)
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import Data.Foldable (toList)
import Data.List (isInfixOf, isPrefixOf, isSuffixOf, nub, sort)
import Data.Maybe (fromMaybe, isJust)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import System.Directory
  ( createDirectory
  , doesFileExist
  , findExecutable
  , getPermissions
  , listDirectory
  , setOwnerExecutable
  , setPermissions
  )
import System.Environment (getEnvironment, lookupEnv)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import qualified System.Info as Info
import System.IO (hSetBinaryMode)
import System.IO.Temp (withSystemTempDirectory)
import System.Process (StdStream (..), proc, waitForProcess, withCreateProcess)
import qualified System.Process as Process
import System.Timeout (timeout)
import Test.Hspec

-- | Run the @l4@ binary with these arguments: 'Nothing' inherits this
-- process's environment, @'Just' env@ replaces it. Gives the exit status,
-- standard output and standard error.
type Runner = Maybe [(String, String)] -> [String] -> IO (ExitCode, String, String)

----------------------------------------------------------------------------
-- Fixtures
----------------------------------------------------------------------------

fixtureDir :: FilePath
fixtureDir = "tests-cli/fixtures"

proveFixture, verifyFixture, coverageFixture :: String -> FilePath
proveFixture n = fixtureDir </> "prove" </> (n <> ".l4")
verifyFixture n = fixtureDir </> "verify" </> (n <> ".l4")
coverageFixture n = fixtureDir </> "coverage" </> (n <> ".l4")

assumedFixture, typeErrorFixture, parseErrorFixture :: FilePath
assumedFixture = fixtureDir </> "assert-assumed.l4"
typeErrorFixture = fixtureDir </> "typecheck-error.l4"
parseErrorFixture = fixtureDir </> "garbage.l4"

proveNames, coverageNames :: [String]
proveNames =
  [ "assumed-right", "collide", "ctor-names", "decided-fail", "defect", "exact", "field-read", "floor-monotone"
  , "hash-name", "integers", "lf2", "locals", "numbers", "out-of-fragment", "records"
  , "refuse", "same-line", "second-fails", "second-holds", "second-mixed", "twin-model" ]
coverageNames =
  [ "assume", "bands", "countdown", "guard-raises", "guarded-leaf", "io", "lazy-field"
  , "many-bands", "no-condition", "or-leaves", "refuses", "unread", "varies" ]

-- | Every file these tests read, for the suite to check before it runs.
fixtures :: [FilePath]
fixtures =
  [assumedFixture, typeErrorFixture, parseErrorFixture]
    <> map proveFixture proveNames
    <> map (verifyFixture . fst) verifyFindingsTable
    <> map coverageFixture coverageNames

spec :: FilePath -> Runner -> Spec
spec bin run = do
  proveSpec bin run
  verifySpec bin run
  coverageSpec bin run

----------------------------------------------------------------------------
-- l4 prove
----------------------------------------------------------------------------

proveSpec :: FilePath -> Runner -> Spec
proveSpec bin run = describe "l4 prove" $ do
  let l4 = run Nothing

  it "refutes both polarities of an assertion on an assumed BOOLEAN, with the value that refutes each" $ withZ3 $ do
    (code, sout, _) <- l4 ["prove", assumedFixture]
    code `shouldBe` ExitFailure 2
    verdictOf 7 sout `shouldBe` "refuted"
    verdictOf 8 sout `shouldBe` "refuted"
    verdictOf 9 sout `shouldBe` "refuted"
    unwords (rowFor 7 sout) `shouldSatisfy` ("counterexample: b = FALSE" `isInfixOf`)
    unwords (rowFor 8 sout) `shouldSatisfy` ("counterexample: b = TRUE" `isInfixOf`)
    unwords (rowFor 9 sout) `shouldSatisfy` ("counterexample: b = FALSE" `isInfixOf`)
    -- a counterexample is reported only once the evaluator agrees
    unwords (rowFor 7 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

  it "proves, refutes and leaves to the evaluator the right #ASSERTs over NUMBER" $ withZ3 $ do
    (code, sout, _) <- l4 ["prove", proveFixture "numbers"]
    code `shouldBe` ExitFailure 2
    map (`verdictOf` sout) [12, 15, 18, 22, 25, 28]
      `shouldBe` ["proved", "proved", "proved", "refuted", "refuted", "holds"]
    -- the only point at which x / x raises is 0, and the replay must raise too
    unwords (rowFor 25 sout) `shouldSatisfy` ("counterexample: x = 0" `isInfixOf`)
    unwords (rowFor 25 sout) `shouldSatisfy` ("raises" `isInfixOf`)
    -- an #ASSERT that reads no ASSUME is the evaluator's, and is not counted as proved
    sout `shouldSatisfy` ("6 #ASSERTs: 3 proved, 2 refuted, 1 decided by the evaluator" `isInfixOf`)
    sout `shouldSatisfy` ("solver: " `isInfixOf`)
    (_, env) <- jsonRun run ["prove", "--json", proveFixture "numbers"]
    field "summary" env `shouldBe` Just (Object (KeyMap.fromList
      [ (Key.fromString k, Number n)
      | (k, n) <- [ ("proved", 3), ("refuted", 2), ("unknown", 0), ("defect", 0)
                  , ("holds", 1), ("fails", 0), ("error", 0), ("refused", 0) ] ]))
    [ (l, v) | a <- arrayAt "assertions" env, Just l <- [intAt "line" a], Just v <- [stringAt "verdict" a] ]
      `shouldBe` [(12, "proved"), (15, "proved"), (18, "proved"), (22, "refuted"), (25, "refuted"), (28, "holds")]

  it "reads an ASSUME on the right of EQUALS as waiting for an input, as on the left" $ withZ3 $ do
    (code, sout, _) <- l4 ["prove", "--color", "never", proveFixture "assumed-right"]
    code `shouldBe` ExitSuccess
    map (`verdictOf` sout) [5, 6] `shouldBe` ["proved", "proved"]

  it "reports a REFUSE as the evaluator's refusal, and as out of fragment under an ASSUME" $ withZ3 $ do
    (code, sout, _) <- l4 ["prove", "--color", "never", proveFixture "refuse"]
    code `shouldBe` ExitFailure 3
    map (`verdictOf` sout) [17, 18, 19] `shouldBe` ["refused", "holds", "unknown"]
    unwords (rowFor 17 sout) `shouldSatisfy` ("this schedule is not encoded for years before 2000" `isInfixOf`)
    detailsOf 19 sout `shouldBe` ["out of fragment: REFUSE"]

  it "unfolds a CONSIDER over an enumeration and reads a record's fields" $ withZ3 $ do
    (code, sout, _) <- l4 ["prove", proveFixture "records"]
    code `shouldBe` ExitFailure 2
    verdictOf 19 sout `shouldBe` "proved"
    verdictOf 22 sout `shouldBe` "refuted"
    unwords (rowFor 22 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

  it "reports what it cannot lower as unknown, naming the reason, and exits 3" $ withZ3 $ do
    (code, sout, _) <- l4 ["prove", proveFixture "out-of-fragment"]
    code `shouldBe` ExitFailure 3
    verdictOf 6 sout `shouldBe` "unknown"
    unwords (rowFor 6 sout) `shouldSatisfy` ("out of fragment: STRING" `isInfixOf`)

  -- The positive control for the replay of a model: the encoding is known to
  -- be wrong at p = 0 (a record passed to another rule is lowered as if every
  -- field were read), and the replay must say so instead of reporting a
  -- counterexample.
  it "reports a model the evaluator rejects as a DEFECT, never as refuted, and exits 4" $ withZ3 $ do
    (code, sout, _) <- l4 ["prove", proveFixture "defect"]
    code `shouldBe` ExitFailure 4
    verdictOf 17 sout `shouldBe` "DEFECT"
    unwords (rowFor 17 sout) `shouldSatisfy` ("fails at p = 0, but the evaluator says it holds there" `isInfixOf`)

  -- A guard such as ISINTEGER is a hypothesis of its own obligation and never
  -- changes a NUMBER's sort, or the unguarded assertion would be "proved" over
  -- the integers.
  it "keeps a NUMBER a real number whatever guard an assertion carries" $ withZ3 $ do
    (code, sout, _) <- l4 ["prove", proveFixture "integers"]
    code `shouldBe` ExitFailure 2
    verdictOf 7 sout `shouldBe` "refuted"
    unwords (rowFor 7 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)
    verdictOf 10 sout `shouldBe` "proved"

  it "fails with a named reason when Z3_EXE names a file that does not exist" $ do
    env <- envWith [("Z3_EXE", "/nonexistent/z3")]
    (code, _, serr) <- run (Just env) ["prove", assumedFixture]
    code `shouldBe` ExitFailure 1
    serr `shouldSatisfy` ("Z3_EXE is set to /nonexistent/z3, which does not exist" `isInfixOf`)

  it "writes portable SMT-LIB2 with every user name prefixed, and needs no solver to do it" $
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      env <- envWith [("Z3_EXE", "/nonexistent/z3")]
      (code, sout, _) <- run (Just env) ["prove", proveFixture "numbers", "--emit-smt", dir]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("no solver was run" `isInfixOf`)
      files <- listDirectory dir
      length files `shouldBe` 5
      pi' <- readUtf8 (dir </> "numbers-22-1.smt2")
      -- `pi` is a theory symbol in some solvers; the user's must not be it
      pi' `shouldSatisfy` ("(declare-const |l4_pi| Real)" `isInfixOf`)
      pi' `shouldNotSatisfy` ("(declare-const pi " `isInfixOf`)
      pi' `shouldNotSatisfy` ("|pi|" `isInfixOf`)
      pi' `shouldSatisfy` ("(set-logic ALL)" `isInfixOf`)
      -- no solver-specific options or tactics
      pi' `shouldNotSatisfy` (":timeout" `isInfixOf`)
      pi' `shouldNotSatisfy` ("check-sat-using" `isInfixOf`)
      -- the header names the #ASSERT the script came from
      pi' `shouldSatisfy` ("; l4 prove: the negation of the #ASSERT at numbers.l4:22:" `isPrefixOf`)
      twice <- readUtf8 (dir </> "numbers-12-1.smt2")
      twice `shouldSatisfy` ("(define-fun |l4_twice|" `isInfixOf`)

  it "gives two #ASSERTs on one source line two scripts, named by line and column" $
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      (code, _, _) <- l4 ["prove", proveFixture "same-line", "--emit-smt", dir]
      code `shouldBe` ExitSuccess
      files <- listDirectory dir
      sort files `shouldBe` ["same-line-6-1.smt2", "same-line-6-13.smt2"]
      first <- readUtf8 (dir </> "same-line-6-1.smt2")
      second <- readUtf8 (dir </> "same-line-6-13.smt2")
      first `shouldSatisfy` ("(assert (not (and |l4.defined| |l4.goal|)))" `isInfixOf`)
      first `shouldSatisfy` ("(define-fun |l4.goal| () Bool |l4_b|)" `isInfixOf`)
      second `shouldSatisfy` ("(define-fun |l4.goal| () Bool (not |l4_b|))" `isInfixOf`)

  -- Two parameter names a lossy sanitiser would map to one symbol give
  -- duplicate binders, and the solver's shadowing turns a FALSE assertion
  -- into "proved".
  it "keeps two parameters whose names differ only in `|` and `_` apart" $ withZ3 $ do
    (code, sout, _) <- l4 ["prove", proveFixture "collide"]
    code `shouldBe` ExitFailure 2
    verdictOf 12 sout `shouldBe` "refuted"
    unwords (rowFor 12 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

  it "lowers zero-parameter WHERE and LET locals, including one that reads another" $ withZ3 $ do
    (code, sout, _) <- l4 ["prove", proveFixture "locals"]
    code `shouldBe` ExitFailure 2
    map (`verdictOf` sout) [14, 17, 20] `shouldBe` ["proved", "proved", "refuted"]

  it "exits 2 when the evaluator decides an #ASSERT FALSE or it raises" $ do
    (code, sout, _) <- l4 ["prove", proveFixture "decided-fail"]
    code `shouldBe` ExitFailure 2
    verdictOf 3 sout `shouldBe` "fails"
    verdictOf 4 sout `shouldBe` "error"
    sout `shouldSatisfy` ("2 #ASSERTs: 2 decided by the evaluator (2 fail)" `isInfixOf`)

  it "prints a counterexample that is not a whole number exactly" $ withZ3 $ do
    (code, sout, _) <- l4 ["prove", proveFixture "exact"]
    code `shouldBe` ExitFailure 2
    unwords (rowFor 6 sout) `shouldSatisfy` ("counterexample: x = 4 DIVIDED BY 3" `isInfixOf`)

  it "refuses an --emit-smt directory it cannot create in one line, exit 1" $ do
    (code, _, serr) <- l4 ["prove", proveFixture "numbers", "--emit-smt", "/dev/null/x"]
    code `shouldBe` ExitFailure 1
    serr `shouldSatisfy` ("l4 prove: cannot write the scripts to /dev/null/x" `isInfixOf`)
    serr `shouldNotSatisfy` ("CallStack" `isInfixOf`)
    length (lines serr) `shouldBe` 1

  -- `x#2` is what a numbering suffix could make of `x`, and `x 2` what a
  -- sanitiser could: '#' is escaped inside names, so each keeps a symbol of
  -- its own.
  it "keeps an ASSUME spelled `x#2` and one spelled `x 2` apart from `x`" $
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      (code, _, _) <- l4 ["prove", proveFixture "hash-name", "--emit-smt", dir]
      code `shouldBe` ExitSuccess
      script <- readUtf8 (dir </> "hash-name-12-1.smt2")
      filter ("(declare-const " `isPrefixOf`) (lines script)
        `shouldBe` [ "(declare-const |l4_x| Real)", "(declare-const |l4_x 2| Real)", "(declare-const |l4_x_h2| Real)" ]

  -- SMT-LIB makes `|c|` and `c` one symbol when `c` is simple, and cvc5 1.1.2
  -- refuses a quoted symbol as the index of `_ is`, so a tester's constructor
  -- is written bare; its declaration keeps the bars.
  it "writes a constructor's tester with the constructor bare, the spelling cvc5 1.1.2 needs" $
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      (code, _, _) <- l4 ["prove", proveFixture "records", "--emit-smt", dir]
      code `shouldBe` ExitSuccess
      script <- readUtf8 (dir </> "records-19-1.smt2")
      script `shouldSatisfy` ("((_ is l4C_red) |l4p_c|)" `isInfixOf`)
      script `shouldNotSatisfy` ("(_ is |" `isInfixOf`)
      script `shouldSatisfy` ("((|l4C_red|) (|l4C_green|) (|l4C_blue|))" `isInfixOf`)

  it "writes the tester of a field read on a type with several constructors bare too" $
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      (code, _, _) <- l4 ["prove", proveFixture "field-read", "--emit-smt", dir]
      code `shouldBe` ExitSuccess
      script <- readUtf8 (dir </> "field-read-12-1.smt2")
      script `shouldSatisfy` ("(_ is l4C_circle)" `isInfixOf`)
      script `shouldNotSatisfy` ("(_ is |" `isInfixOf`)

  it "spells a spaced choice name and a shared one so that their testers are bare too" $
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      (code, _, _) <- l4 ["prove", proveFixture "ctor-names", "--emit-smt", dir]
      code `shouldBe` ExitSuccess
      script <- readUtf8 (dir </> "ctor-names-34-1.smt2")
      script `shouldSatisfy` ("(_ is l4C_pale_u20_blue)" `isInfixOf`)
      script `shouldSatisfy` ("(_ is l4C_red)" `isInfixOf`)
      script `shouldSatisfy` ("(_ is l4C_red_2)" `isInfixOf`)
      script `shouldNotSatisfy` ("(_ is |" `isInfixOf`)

  it "proves and refutes over those names, reading a spelled constructor back from the model" $ withZ3 $ do
    (code, sout, _) <- l4 ["prove", proveFixture "ctor-names"]
    code `shouldBe` ExitFailure 2
    verdictOf 34 sout `shouldBe` "proved"
    verdictOf 38 sout `shouldBe` "refuted"
    unwords (rowFor 38 sout) `shouldSatisfy` ("counterexample: y = red, x = `pale blue`" `isInfixOf`)
    unwords (rowFor 38 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

  it "refutes an assertion over the three, the evaluator agreeing" $ withZ3 $ do
    (code, sout, _) <- l4 ["prove", proveFixture "hash-name"]
    code `shouldBe` ExitFailure 2
    verdictOf 12 sout `shouldBe` "refuted"
    unwords (rowFor 12 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

  -- L4 evaluates only the fields it reads, so a projection out of a
  -- constructor needs only its own field defined.
  it "proves an assertion that reads one field of a record whose other field would raise" $ withZ3 $ do
    (code, sout, _) <- l4 ["prove", proveFixture "lf2"]
    code `shouldBe` ExitSuccess
    verdictOf 16 sout `shouldBe` "proved"

  secondSolverSpec run
  commonSpec bin run "prove" (proveFixture "decided-fail") "l4 prove"

-- | Where z3 gives no answer, cvc5 is asked the same question.
-- second-holds.l4 and second-fails.l4 have their one #ASSERT on line 6;
-- second-mixed.l4 has three, on lines 6, 7 and 8.
secondSolverSpec :: Runner -> Spec
secondSolverSpec run = describe "a second solver" $ do
  -- The replies are what cvc5 1.4.2 printed for the emitted scripts of these
  -- fixtures, with the values changed to suit each test: symbols that need no
  -- bars printed without them, a negative fraction as `(/ (- 1) 3)`, and
  -- after `unsat` an error for the script's closing get-value, on standard
  -- output, with exit status 0.
  let prove env args = run (Just env) ("prove" : args)
      holds = proveFixture "second-holds"
      fails = proveFixture "second-fails"
      mixed = proveFixture "second-mixed"
      unknownReply = Says "unknown\n((l4_x 0.0) (l4.defined true) (l4.goal true))" 0
      unsatReply = Says "unsat\n(error \"cannot get value unless after a SAT or UNKNOWN response.\")" 0
      -- a counterexample to second-fails.l4
      cvc5Refutes = Says "sat\n((l4_x (/ (- 1) 3)) (l4.defined true) (l4.goal false))" 0
      -- a "counterexample" at which second-fails.l4 holds: a wrong model
      cvc5Wrong = Says "sat\n((l4_x 1.0) (l4.defined true) (l4.goal true))" 0

  it "asks cvc5 the same script when z3 says unknown, and reports cvc5's proof as proved, naming it" $
    withStubSolvers [("z3", unknownReply), ("cvc5", unsatReply)] \dir env -> do
      (code, sout, _) <- prove env [holds]
      code `shouldBe` ExitSuccess
      verdictOf 6 sout `shouldBe` "proved"
      unwords (rowFor 6 sout) `shouldSatisfy` ("proved by cvc5 after z3 gave no answer (the solver said unknown)" `isInfixOf`)
      sout `shouldSatisfy` ("second solver: stub-cvc5 version 0, asked about 1 obligation the first gave no answer to" `isInfixOf`)
      (_, json) <- jsonRunWith run (Just env) ["prove", "--json", holds]
      [ (stringAt "answeredBy" a, [ stringAt "solver" n | n <- arrayAt "noAnswerFrom" a ]) | a <- arrayAt "assertions" json ]
        `shouldBe` [(Just "cvc5", [Just "z3"])]
      -- the same bytes, and the same as --emit-smt writes
      z3In <- readUtf8 (dir </> "z3.in")
      cvc5In <- readUtf8 (dir </> "cvc5.in")
      cvc5In `shouldBe` z3In
      withSystemTempDirectory "l4-prove-smt" \out -> do
        (emitCode, _, _) <- prove env [holds, "--emit-smt", out]
        emitCode `shouldBe` ExitSuccess
        emitted <- readUtf8 (out </> "second-holds-6-1.smt2")
        cvc5In `shouldBe` emitted
      -- cvc5 reads the script on standard input, told its language (z3's
      -- `-smt2 -in` would be refused), and told to print each model value in
      -- full: otherwise it abbreviates a repeated part with `let`, which the
      -- model reader does not read
      readUtf8 (dir </> "cvc5.args") `shouldReturn` "--lang=smt2 --dag-thresh=0\n"

  it "reads cvc5's unsat even when what follows it cannot be read" $
    withStubSolvers [("z3", unknownReply), ("cvc5", Says "unsat\n(error \"this line is cut off" 1)] \_ env -> do
      (code, sout, _) <- prove env [holds]
      code `shouldBe` ExitSuccess
      verdictOf 6 sout `shouldBe` "proved"

  it "asks cvc5 when z3 runs out of time, giving cvc5 the full --timeout" $
    withStubSolvers [("z3", Hangs), ("cvc5", unsatReply)] \_ env -> do
      (code, sout, _) <- prove env [holds, "--timeout", "1"]
      code `shouldBe` ExitSuccess
      verdictOf 6 sout `shouldBe` "proved"
      unwords (rowFor 6 sout) `shouldSatisfy` ("proved by cvc5 after z3 gave no answer (timeout after 1s)" `isInfixOf`)

  -- A counterexample is reported only once the evaluator, run at the
  -- answering solver's values, agrees.
  it "reads a counterexample in cvc5's model format and replays it through the evaluator" $
    withStubSolvers [("z3", unknownReply), ("cvc5", cvc5Refutes)] \_ env -> do
      (code, sout, _) <- prove env [fails]
      code `shouldBe` ExitFailure 2
      verdictOf 6 sout `shouldBe` "refuted"
      unwords (rowFor 6 sout) `shouldSatisfy` ("counterexample: x = -1 DIVIDED BY 3" `isInfixOf`)
      unwords (rowFor 6 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)
      unwords (rowFor 6 sout) `shouldSatisfy` ("refuted by cvc5 after z3 gave no answer" `isInfixOf`)

  it "reports a cvc5 model the evaluator rejects as a DEFECT, naming cvc5, and exits 4" $
    withStubSolvers [("z3", unknownReply), ("cvc5", cvc5Wrong)] \_ env -> do
      (code, sout, _) <- prove env [fails]
      code `shouldBe` ExitFailure 4
      verdictOf 6 sout `shouldBe` "DEFECT"
      unwords (rowFor 6 sout) `shouldSatisfy` ("but the evaluator says it holds there" `isInfixOf`)
      unwords (rowFor 6 sout) `shouldSatisfy` ("answered by cvc5 after z3 gave no answer" `isInfixOf`)

  -- ... and a proof only once the evaluator says TRUE at every sample point.
  -- second-fails.l4 is FALSE below zero, so a cvc5 that says unsat is wrong.
  it "checks cvc5's proof at the sample points, as z3's, and reports a wrong one as a DEFECT" $
    withStubSolvers [("z3", unknownReply), ("cvc5", unsatReply)] \_ env -> do
      (code, sout, _) <- prove env [fails]
      code `shouldBe` ExitFailure 4
      verdictOf 6 sout `shouldBe` "DEFECT"
      unwords (rowFor 6 sout) `shouldSatisfy` ("the solver proved it, but at" `isInfixOf`)
      unwords (rowFor 6 sout) `shouldSatisfy` ("answered by cvc5 after z3 gave no answer" `isInfixOf`)

  -- An answer that still leaves the verdict unknown is not "answered": the
  -- row says what cvc5 said, and the line above it why that is no verdict.
  it "says what cvc5 answered when its answer still leaves the assertion unknown" $
    withStubSolvers
      [ ("z3", unknownReply)
      , ("cvc5", Says "sat\n((l4_x (root-obj (+ (^ x 2) (- 2)) 1)) (l4.defined true) (l4.goal false))" 0) ] \_ env -> do
      (code, sout, _) <- prove env [fails]
      code `shouldBe` ExitFailure 3
      verdictOf 6 sout `shouldBe` "unknown"
      unwords (rowFor 6 sout) `shouldSatisfy` ("model value not a rational" `isInfixOf`)
      unwords (rowFor 6 sout) `shouldSatisfy` ("cvc5 said sat after z3 gave no answer (the solver said unknown)" `isInfixOf`)
      unwords (rowFor 6 sout) `shouldNotSatisfy` ("answered by" `isInfixOf`)

  it "names both solvers' reasons when neither answers, and exits 3" $
    withStubSolvers [("z3", unknownReply), ("cvc5", Hangs)] \dir env -> do
      (code, sout, _) <- prove env [holds, "--timeout", "1"]
      code `shouldBe` ExitFailure 3
      verdictOf 6 sout `shouldBe` "unknown"
      -- z3's reason first, worded as it is with no second solver
      take 1 (detailsOf 6 sout) `shouldBe` ["the solver said unknown"]
      unwords (rowFor 6 sout) `shouldSatisfy` ("cvc5 gave no answer either: timeout after 1s" `isInfixOf`)
      wasAsked dir "cvc5" `shouldReturn` True

  -- Installing cvc5 must not turn an unknown into a failure of cvc5's own:
  -- only a disagreement with the evaluator is a defect.
  it "counts output from cvc5 that it cannot read as no answer, not as a DEFECT" $
    -- the shape of cvc5's reply to a script it cannot parse
    withStubSolvers [("z3", unknownReply), ("cvc5", Says "(error \"Parse Error: <stdin>:2.12: Symbol 'q' not declared as a variable\")" 1)] \_ env -> do
      (code, sout, _) <- prove env [holds]
      code `shouldBe` ExitFailure 3
      verdictOf 6 sout `shouldBe` "unknown"
      unwords (rowFor 6 sout) `shouldSatisfy` ("cvc5 gave no answer either: could not read its output" `isInfixOf`)

  it "without cvc5, reports z3's unknown alone, and says once that it was not retried" $
    withStubSolvers [("z3", unknownReply)] \_ env -> do
      (code, sout, _) <- prove env [holds]
      code `shouldBe` ExitFailure 3
      verdictOf 6 sout `shouldBe` "unknown"
      detailsOf 6 sout `shouldBe` ["the solver said unknown"]
      sout `shouldSatisfy` ("second solver: cvc5 not installed, so 1 obligation stayed unanswered" `isInfixOf`)

  -- A file with several obligations: z3 answers the one on line 7, and gives
  -- no answer to those on lines 6 and 8.
  it "asks cvc5 only about the obligations z3 gave no answer to, and starts it once" $
    withStubSolvers
      [ ("z3", ByPosition [("second-mixed.l4:7:", unsatReply)] unknownReply)
      , ("cvc5", unsatReply) ] \dir env -> do
      (code, sout, _) <- prove env [mixed]
      code `shouldBe` ExitSuccess
      map (`verdictOf` sout) [6, 7, 8] `shouldBe` ["proved", "proved", "proved"]
      unwords (rowFor 6 sout) `shouldSatisfy` ("proved by cvc5 after z3 gave no answer (the solver said unknown)" `isInfixOf`)
      rowFor 7 sout `shouldSatisfy` ((== 1) . length)
      unwords (rowFor 8 sout) `shouldSatisfy` ("proved by cvc5 after z3 gave no answer (the solver said unknown)" `isInfixOf`)
      sout `shouldSatisfy` ("second solver: stub-cvc5 version 0, asked about 2 obligations the first gave no answer to" `isInfixOf`)
      timesAsked dir "z3" `shouldReturn` 3
      timesAsked dir "cvc5" `shouldReturn` 2
      timesStarted dir "cvc5" `shouldReturn` 1

  it "without cvc5, counts in one line every obligation z3 gave no answer to" $
    withStubSolvers [("z3", ByPosition [("second-mixed.l4:7:", unsatReply)] unknownReply)] \_ env -> do
      (code, sout, _) <- prove env [mixed]
      code `shouldBe` ExitFailure 3
      map (`verdictOf` sout) [6, 7, 8] `shouldBe` ["unknown", "proved", "unknown"]
      detailsOf 6 sout `shouldBe` ["the solver said unknown"]
      sout `shouldSatisfy` ("second solver: cvc5 not installed, so 2 obligations stayed unanswered" `isInfixOf`)
      length (filter ("second solver" `isInfixOf`) (lines sout)) `shouldBe` 1

  it "never starts cvc5 when z3 answers every obligation" $
    withStubSolvers [("z3", unsatReply), ("cvc5", unsatReply)] \dir env -> do
      (code, sout, _) <- prove env [mixed]
      code `shouldBe` ExitSuccess
      sout `shouldNotSatisfy` ("second solver" `isInfixOf`)
      timesStarted dir "cvc5" `shouldReturn` 0
      -- the record works: z3 was started, and asked about all three
      timesStarted dir "z3" `shouldReturn` 1
      timesAsked dir "z3" `shouldReturn` 3

  -- The first solver is read strictly: output it cannot read is a DEFECT, and
  -- cvc5 is not asked. Only a first solver that cannot be started, runs out
  -- of time or says unknown has given no answer.
  it "reports a z3 that exits with no output as a DEFECT, and does not ask cvc5" $
    withStubSolvers [("z3", Says "" 134), ("cvc5", unsatReply)] \dir env -> do
      (code, sout, _) <- prove env [holds]
      code `shouldBe` ExitFailure 4
      verdictOf 6 sout `shouldBe` "DEFECT"
      unwords (rowFor 6 sout) `shouldSatisfy` ("the solver printed nothing" `isInfixOf`)
      wasAsked dir "cvc5" `shouldReturn` False

  it "reads z3 strictly as the first solver: unsat followed by output it cannot read is a DEFECT" $
    withStubSolvers [("z3", Says "unsat\n(error \"this line is cut off" 0), ("cvc5", unsatReply)] \dir env -> do
      (code, sout, _) <- prove env [holds]
      code `shouldBe` ExitFailure 4
      verdictOf 6 sout `shouldBe` "DEFECT"
      unwords (rowFor 6 sout) `shouldSatisfy` ("could not read the solver's output" `isInfixOf`)
      wasAsked dir "cvc5" `shouldReturn` False

  -- Controls: where z3 answers, nothing about the run changes.
  it "without cvc5, says nothing about a second solver when z3 answers every obligation" $
    withStubSolvers [("z3", unsatReply)] \_ env -> do
      (code, sout, _) <- prove env [holds]
      code `shouldBe` ExitSuccess
      verdictOf 6 sout `shouldBe` "proved"
      sout `shouldNotSatisfy` ("second solver" `isInfixOf`)
      sout `shouldNotSatisfy` ("cvc5" `isInfixOf`)

  it "does not ask cvc5 when z3 proves the assertion" $
    withStubSolvers [("z3", unsatReply), ("cvc5", cvc5Refutes)] \dir env -> do
      (code, sout, _) <- prove env [holds]
      code `shouldBe` ExitSuccess
      rowFor 6 sout `shouldSatisfy` ((== 1) . length)
      sout `shouldNotSatisfy` ("second solver" `isInfixOf`)
      wasAsked dir "cvc5" `shouldReturn` False

  it "does not ask cvc5 when z3 refutes the assertion" $
    withStubSolvers
      [ ("z3", Says "sat\n((|l4_x| (- 1.0))\n (|l4.defined| true)\n (|l4.goal| false))" 0)
      , ("cvc5", unsatReply) ] \dir env -> do
      (code, sout, _) <- prove env [fails]
      code `shouldBe` ExitFailure 2
      verdictOf 6 sout `shouldBe` "refuted"
      unwords (rowFor 6 sout) `shouldSatisfy` ("counterexample: x = -1" `isInfixOf`)
      unwords (rowFor 6 sout) `shouldNotSatisfy` ("cvc5" `isInfixOf`)
      wasAsked dir "cvc5" `shouldReturn` False

  -- Discovery mirrors z3's: CVC5_EXE first, and a configured path that does
  -- not exist is a hard failure; then cvc5 on PATH.
  it "fails with a named reason when CVC5_EXE names a file that does not exist" $
    withStubSolvers [("z3", unsatReply)] \_ env -> do
      (code, _, serr) <- prove (("CVC5_EXE", "/nonexistent/cvc5") : env) [holds]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("CVC5_EXE is set to /nonexistent/cvc5, which does not exist" `isInfixOf`)

  it "finds cvc5 through CVC5_EXE" $
    -- named so that a PATH lookup for `cvc5` cannot find it
    withStubSolvers [("z3", unknownReply), ("my-cvc5", unsatReply)] \dir env -> do
      (code, sout, _) <- prove (("CVC5_EXE", dir </> "bin" </> "my-cvc5") : env) [holds]
      code `shouldBe` ExitSuccess
      verdictOf 6 sout `shouldBe` "proved"
      sout `shouldSatisfy` ("second solver: stub-my-cvc5 version 0" `isInfixOf`)

  it "prefers CVC5_EXE to a cvc5 on PATH" $
    withStubSolvers [("z3", unknownReply), ("cvc5", unknownReply), ("my-cvc5", unsatReply)] \dir env -> do
      (code, sout, _) <- prove (("CVC5_EXE", dir </> "bin" </> "my-cvc5") : env) [holds]
      code `shouldBe` ExitSuccess
      verdictOf 6 sout `shouldBe` "proved"
      sout `shouldSatisfy` ("second solver: stub-my-cvc5 version 0" `isInfixOf`)
      timesStarted dir "cvc5" `shouldReturn` 0
      wasAsked dir "cvc5" `shouldReturn` False

  -- A cvc5 that is there but cannot be run is no second solver, not a
  -- failure of the run: cvc5 is optional unless --solver names it.
  it "treats a cvc5 that cannot be run as absent, naming why, when no --solver names it" $
    withStubSolvers [("z3", unknownReply)] \dir env -> do
      let notRunnable = dir </> "not-runnable-cvc5"
      writeFile notRunnable "this file is not a program\n"
      (code, sout, _) <- prove (("CVC5_EXE", notRunnable) : env) [holds]
      code `shouldBe` ExitFailure 3
      verdictOf 6 sout `shouldBe` "unknown"
      detailsOf 6 sout `shouldBe` ["the solver said unknown"]
      sout `shouldSatisfy` ("second solver: cvc5 could not run " `isInfixOf`)
      sout `shouldSatisfy` (", so 1 obligation stayed unanswered" `isInfixOf`)

  -- --solver chooses the solvers and their order.
  it "--solver z3 asks z3 alone" $
    withStubSolvers [("z3", unknownReply), ("cvc5", unsatReply)] \dir env -> do
      (code, sout, _) <- prove env [holds, "--solver", "z3"]
      code `shouldBe` ExitFailure 3
      verdictOf 6 sout `shouldBe` "unknown"
      detailsOf 6 sout `shouldBe` ["the solver said unknown"]
      sout `shouldNotSatisfy` ("second solver" `isInfixOf`)
      wasAsked dir "cvc5" `shouldReturn` False

  it "--solver cvc5 asks cvc5 alone, and needs no z3" $
    withStubSolvers [("cvc5", unsatReply)] \_ env -> do
      (code, sout, _) <- prove env [holds, "--solver", "cvc5"]
      code `shouldBe` ExitSuccess
      verdictOf 6 sout `shouldBe` "proved"
      rowFor 6 sout `shouldSatisfy` ((== 1) . length)
      sout `shouldSatisfy` ("solver: stub-cvc5 version 0" `isInfixOf`)

  it "--solver cvc5 --solver z3 asks cvc5 first, and z3 where cvc5 gives no answer" $
    withStubSolvers [("z3", unsatReply), ("cvc5", unknownReply)] \_ env -> do
      (code, sout, _) <- prove env [holds, "--solver", "cvc5", "--solver", "z3"]
      code `shouldBe` ExitSuccess
      verdictOf 6 sout `shouldBe` "proved"
      unwords (rowFor 6 sout) `shouldSatisfy` ("proved by z3 after cvc5 gave no answer (the solver said unknown)" `isInfixOf`)
      sout `shouldSatisfy` ("second solver: stub-z3 version 0, asked about 1 obligation the first gave no answer to" `isInfixOf`)

  -- How strictly a reply is read goes by the order the solvers are asked in,
  -- not by which solver it is.
  it "reads the first solver asked strictly, whichever it is: --solver cvc5 output it cannot read is a DEFECT" $
    withStubSolvers [("cvc5", Says "(error \"Parse Error: <stdin>:2.12: Symbol 'q' not declared as a variable\")" 1)] \_ env -> do
      (code, sout, _) <- prove env [holds, "--solver", "cvc5"]
      code `shouldBe` ExitFailure 4
      verdictOf 6 sout `shouldBe` "DEFECT"
      unwords (rowFor 6 sout) `shouldSatisfy` ("unexpected solver output: (error" `isInfixOf`)

  it "--solver cvc5 --solver z3 counts z3 output it cannot read as no answer, z3 being asked second" $
    withStubSolvers [("cvc5", unknownReply), ("z3", Says "(oops" 0)] \_ env -> do
      (code, sout, _) <- prove env [holds, "--solver", "cvc5", "--solver", "z3"]
      code `shouldBe` ExitFailure 3
      verdictOf 6 sout `shouldBe` "unknown"
      unwords (rowFor 6 sout) `shouldSatisfy` ("z3 gave no answer either: could not read its output" `isInfixOf`)

  it "--solver cvc5 with no cvc5 to be found is a named failure, exit 1" $
    withStubSolvers [("z3", unsatReply)] \_ env -> do
      (code, _, serr) <- prove env [holds, "--solver", "cvc5"]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("--solver cvc5 was asked for, but no cvc5 was found: install it, or set CVC5_EXE to its path" `isInfixOf`)

  it "--solver refuses a solver it does not know, naming the two it does" $
    withStubSolvers [("z3", unsatReply)] \_ env -> do
      (code, _, serr) <- prove env [holds, "--solver", "yices"]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("the solvers are z3 and cvc5" `isInfixOf`)

  it "--solver refuses a solver named twice" $
    withStubSolvers [("z3", unsatReply)] \_ env -> do
      (code, _, serr) <- prove env [holds, "--solver", "z3", "--solver", "z3"]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("--solver z3 is given twice" `isInfixOf`)

  -- With the real solvers. Each is PENDING where cvc5 is not installed.
  describe "with the real cvc5" $ do
    let l4 = run Nothing
    it "proves the FLOOR-of-a-product monotonicity claim with cvc5 alone" $ withCvc5 $ do
      (code, sout, _) <- l4 ["prove", proveFixture "floor-monotone", "--solver", "cvc5", "--timeout", "30"]
      code `shouldBe` ExitSuccess
      verdictOf 18 sout `shouldBe` "proved"
      sout `shouldSatisfy` ("solver: " `isInfixOf`)

    it "proves it by default, cvc5 answering where z3 gives no answer" $ withZ3 $ withCvc5 $ do
      (code, sout, _) <- l4 ["prove", proveFixture "floor-monotone", "--timeout", "5"]
      code `shouldBe` ExitSuccess
      verdictOf 18 sout `shouldBe` "proved"
      unless ("proved by cvc5 after z3 gave no answer" `isInfixOf` unwords (rowFor 18 sout)) $
        pendingWith "z3 proved it on its own within 5 s, so the second solver was not exercised"

    it "reads cvc5's own model for a counterexample that is not a whole number" $ withCvc5 $ do
      (code, sout, _) <- l4 ["prove", proveFixture "exact", "--solver", "cvc5"]
      code `shouldBe` ExitFailure 2
      unwords (rowFor 6 sout) `shouldSatisfy` ("counterexample: x = 4 DIVIDED BY 3" `isInfixOf`)
      unwords (rowFor 6 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

    -- cvc5 abbreviates a part repeated in a model value with `let` unless it
    -- is told not to: this counterexample's two fields hold equal records.
    it "reads cvc5's own model for a record whose two fields hold equal values" $ withCvc5 $ do
      (code, sout, _) <- l4 ["prove", proveFixture "twin-model", "--solver", "cvc5"]
      code `shouldBe` ExitFailure 2
      verdictOf 16 sout `shouldBe` "refuted"
      unwords (rowFor 16 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

    it "reads cvc5's own model for a negative counterexample" $ withCvc5 $ do
      (code, sout, _) <- l4 ["prove", proveFixture "second-fails", "--solver", "cvc5"]
      code `shouldBe` ExitFailure 2
      verdictOf 6 sout `shouldBe` "refuted"
      unwords (rowFor 6 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

    -- The emitted scripts are portable: cvc5 reaches z3's verdicts.
    it "reaches z3's verdicts on the NUMBER and record fixtures" $ withCvc5 $ do
      (_, numbers, _) <- l4 ["prove", proveFixture "numbers", "--solver", "cvc5"]
      map (`verdictOf` numbers) [12, 15, 18, 22, 25, 28]
        `shouldBe` ["proved", "proved", "proved", "refuted", "refuted", "holds"]
      (_, records, _) <- l4 ["prove", proveFixture "records", "--solver", "cvc5"]
      map (`verdictOf` records) [19, 22] `shouldBe` ["proved", "refuted"]

    -- Every one of these scripts tests for a constructor, which cvc5 1.1.2
    -- reads only when the tester names it bare.
    it "reaches z3's verdicts on a field read and on spelled choice names" $ withCvc5 $ do
      (_, fieldRead, _) <- l4 ["prove", proveFixture "field-read", "--solver", "cvc5"]
      verdictOf 12 fieldRead `shouldBe` "refuted"
      (_, names, _) <- l4 ["prove", proveFixture "ctor-names", "--solver", "cvc5"]
      map (`verdictOf` names) [34, 38] `shouldBe` ["proved", "refuted"]
      unwords (rowFor 38 names) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

----------------------------------------------------------------------------
-- l4 verify
----------------------------------------------------------------------------

verifySpec :: FilePath -> Runner -> Spec
verifySpec bin run = describe "l4 verify" $ do
  let l4 = run Nothing
      verifyJson args = jsonRun run ("verify" : "--json" : args)

  it "reports no findings on a clean module and exits 0" $ do
    (code, sout, serr) <- l4 ["verify", verifyFixture "clean"]
    code `shouldBe` ExitSuccess
    unless ("2 decisions checked: no findings" `isInfixOf` sout) $
      expectationFailure ("expected a summary with no findings\n" ++ sout ++ serr)

  it "states its propositional bound in the report, not only in --help" $ do
    (_, sout, _) <- l4 ["verify", verifyFixture "clean"]
    sout `shouldSatisfy` ("a propositional check" `isInfixOf`)
    sout `shouldSatisfy` ("silence is not a proof" `isInfixOf`)

  it "states the same bound in --help, where a caller reads it first" $ do
    (_, sout, _) <- l4 ["verify", "--help"]
    sout `shouldSatisfy` ("PROPOSITIONAL" `isInfixOf`)
    sout `shouldSatisfy` ("--no-coalesce-atoms" `isInfixOf`)

  it "renders that bound as paragraphs, not as one reflowed wall" $ do
    (_, sout, _) <- l4 ["verify", "--help"]
    let heading = "WHAT A CLEAN RUN PROVES, AND WHAT IT DOES NOT"
    unless (any ((== heading) . dropWhile (== ' ')) (lines sout)) $
      expectationFailure ("the bound's heading should stand on its own line. Got:\n" ++ sout)

  it "emits a well-shaped JSON report with ok true on a clean module" $ do
    (code, env) <- verifyJson [verifyFixture "clean"]
    code `shouldBe` ExitSuccess
    field "ok" env `shouldBe` Just (Bool True)
    field "decisions" env `shouldSatisfy` isJust
    summaryInt "findings" env `shouldBe` Just 0

  it "exits 2 on a decision no assignment can satisfy, as unsat" $
    expectFinding run [verifyFixture "unsat"] "unsat"

  it "exits 2 on an OR limb that cannot hold where it sits, reported once" $ do
    expectFinding run [verifyFixture "dead-branch"] "dead-branch"
    -- the rule as written is walked too, for a redundant condition; reported
    -- from both walks, the dead branch would be here twice
    (_, env) <- verifyJson [verifyFixture "dead-branch"]
    lookup "`one limb is inoperative`" (findingSites env)
      `shouldBe` Just [("dead-branch", "body.and[1].or[0]")]

  it "exits 2 on a conjunct its own siblings already entail" $
    expectFinding run [verifyFixture "vacuous-guard"] "vacuous-guard"

  it "exits 2 on a rule scope nobody can be in" $
    expectFinding run [verifyFixture "seam", "--decision", "`a rule that reaches nobody`"] "vacuous-guard"

  it "exits 2 when everyone in a rule's scope is in breach" $
    expectFinding run [verifyFixture "seam", "--decision", "`everyone in scope is in breach`"] "unreachable-outcome"

  it "exits 2 when a rule's scope already implies its requirement" $
    expectFinding run [verifyFixture "seam", "--decision", "`a requirement that adds nothing`"] "unreachable-outcome"

  -- The seam's findings are the normal form's, and each is reported once.
  it "reports each finding at a rule's seam once, at its place in the normal form" $ do
    (_, env) <- verifyJson [verifyFixture "seam"]
    let found = findingSites env
    lookup "`a rule that reaches nobody`" found `shouldBe` Just [("vacuous-guard", "body.scope")]
    lookup "`everyone in scope is in breach`" found `shouldBe` Just [("unreachable-outcome", "body")]
    lookup "`a requirement that adds nothing`" found `shouldBe` Just [("unreachable-outcome", "body")]
    -- none of them is placed in the source: the normal form is not in it
    [ nm | (nm, f) <- findingObjects env, isJust (field "writtenAt" f) ] `shouldBe` []
    -- an unsatisfiable requirement: the walk over the rule as written reaches
    -- it too, and would say `unsat` a second time if it reported one
    (_, nested) <- verifyJson [verifyFixture "unsat-requirement"]
    lookup "`a requirement nobody can meet`" (findingSites nested)
      `shouldBe` Just [("unreachable-outcome", "body"), ("unsat", "body.requirement")]
    [ nm | (nm, f) <- findingObjects nested, isJust (field "writtenAt" f) ] `shouldBe` []

  -- `x XOR y` normalises into a CNF containing `x OR NOT x`; clean.l4's first
  -- decision is an xor.
  it "does not report the tautological clauses CNF distribution manufactures" $ do
    (code, sout, _) <- l4 ["verify", "--json", verifyFixture "clean"]
    code `shouldBe` ExitSuccess
    sout `shouldNotSatisfy` ("vacuous-guard" `isInfixOf`)

  -- `(a AND b) OR ((NOT a) AND e)` distributes into four clauses, and the
  -- last, `b OR e`, follows from the two before it. Nothing the drafter wrote
  -- is redundant in any rule of this file.
  it "does not report a clause the normal form manufactured, however it is entailed" $ do
    (code, env) <- verifyJson [verifyFixture "manufactured-clauses"]
    code `shouldBe` ExitSuccess
    let found = findingSites env
    forM_ ["eligible", "`eligible, as a choice`", "`three ways in`", "`exclusive rows`"] \nm ->
      lookup nm found `shouldBe` Just []
    -- clean because all four were analysed, not because some were skipped
    summaryInt "analysed" env `shouldBe` Just 4
    summaryInt "skipped" env `shouldBe` Just 0

  -- A condition the drafter did write that excludes nothing is reported, once,
  -- at the place it sits in the rule as written, and the report says where
  -- that is in the source.
  it "reports a redundant condition the drafter wrote, once, where it is written" $ do
    let fixture = verifyFixture "written-guards"
    (_, env) <- verifyJson [fixture]
    let found = findingSites env
        redundantAt site = Just [("vacuous-guard", site)]
    lookup "`a hurdle in two parts`" found `shouldBe` redundantAt "body.and[1]"
    lookup "`a hurdle inside a limb`" found `shouldBe` redundantAt "body.or[0].and[1]"
    lookup "`a hurdle in the requirement`" found `shouldBe` redundantAt "body.requirement.and[1]"
    lookup "`a hurdle in a row`" found `shouldBe` redundantAt "body.and[1].and[1]"
    (_, plain) <- verifyJson [verifyFixture "vacuous-guard"]
    lookup "`the second hurdle is not one`" (findingSites plain) `shouldBe` redundantAt "body.and[1]"
    lookup "`a hurdle in two brackets`" found `shouldBe` redundantAt "body.and[1].or[0].and[0]"
    lookup "`a hurdle in an ELSE`" found `shouldBe` redundantAt "body.and[1].and[1]"
    lookup "`a hurdle in an OTHERWISE`" found `shouldBe` redundantAt "body.or[1].and[1].and[1]"
    lookup "`a hurdle through a call`" found `shouldBe` redundantAt "body.and[1]"
    lookup "either" found `shouldBe` Just []
    lookup "`a hurdle in a test`" found `shouldBe` Just []
    -- under a NOT, a conjunct the context entails is the normal form's dead
    -- branch, and is reported as that alone
    lookup "`a hurdle under a NOT`" found `shouldBe` Just [("dead-branch", "body.and[1].or[0]")]
    lookup "`a hurdle in an alternative under a NOT`" found `shouldBe` Just [("dead-branch", "body.and[2].or[0]")]
    -- a conjunct under a NOT that the normal form reports no dead branch for
    -- is reported as a redundant condition
    lookup "`a hurdle inside a NOT`" found `shouldBe` redundantAt "body.and[1].not.and[1]"
    lookup "`a hurdle under a NOT in an alternative`" found `shouldBe` redundantAt "body.or[0].and[1].not.and[0]"
    source <- lines <$> readUtf8 fixture
    let lineAt n = case drop (n - 1) source of
          l : _ -> l
          [] -> ""
        startsWith nm want = case writtenAtOf env nm of
          [(line, col)] -> take (length want) (drop (col - 1) (lineAt line)) `shouldBe` want
          other -> expectationFailure ("expected one writtenAt for " ++ nm ++ ", got " ++ show other)
    -- where each is written: the condition's first word, not a bracket before it
    startsWith "`a hurdle in two parts`" "x OR (q AND r))"
    startsWith "`a hurdle inside a limb`" "p OR q))"
    startsWith "`a hurdle in the requirement`" "x OR y))"
    startsWith "`a hurdle in a row`" "x OR y)"
    startsWith "`a hurdle in two brackets`" "a AND b) OR c)"
    startsWith "`a hurdle in an ELSE`" "x OR y)"
    startsWith "`a hurdle in an OTHERWISE`" "x OR y)"
    startsWith "`a hurdle through a call`" "`either` a b"
    lookup "`a hurdle through an infix call`" found `shouldBe` redundantAt "body.and[2]"
    startsWith "`a hurdle through an infix call`" "a AND b) `or else` c)"
    startsWith "`a hurdle inside a NOT`" "a OR b))"
    -- a condition whose first word is a parameter is placed in the local
    -- definition, where it is written, not at the argument of the call
    map fst (writtenAtOf env "`a hurdle in a definition`") `shouldBe` [60, 60]
    -- the text report gives the kind, where the condition is written, and it
    (_, text, _) <- l4 ["verify", fixture]
    any ((== ["redundant", "23:16", "p", "OR", "q"]) . words) (lines text) `shouldBe` True

  -- Under a NOT, a conjunct the context entails is left out where the normal
  -- form reports its negation as a dead branch in the same part of the rule
  -- (scope or requirement) with no atom the NOT does not have.
  it "reports a condition under a NOT that a dead branch elsewhere in the rule means" $ do
    (_, env) <- verifyJson [verifyFixture "dead-branch-elsewhere"]
    let found = findingSites env
        dead site = ("dead-branch", site)
        redundant site = ("vacuous-guard", site)
    lookup "`the dead branch is in the scope`" found
      `shouldBe` Just [dead "body.scope.and[1].or[1]", dead "body.requirement.and[1].or[1]", redundant "body.requirement.and[1].not.and[1]"]
    lookup "`no dead branch in the scope`" found
      `shouldBe` Just [dead "body.requirement.and[1].or[1]", redundant "body.requirement.and[1].not.and[1]"]
    lookup "`the dead branch is a call`" found
      `shouldBe` Just [dead "body.and[1].or[1]", dead "body.and[4].or[2]", redundant "body.and[1].not.and[1]"]
    lookup "`the dead branch is in the requirement`" found
      `shouldBe` Just [dead "body.requirement.and[1].or[0]", redundant "body.scope.or[0].and[1].not.and[0]"]
    lookup "`the dead branch is the call under the NOT`" found
      `shouldBe` Just [dead "body.and[1].or[0]"]
    lookup "`a condition under two NOTs`" found
      `shouldBe` Just [dead "body.and[1].or[0]", redundant "body.and[0]", redundant "body.and[2].not.not.and[0]"]
    lookup "either" found `shouldBe` Just []
    concat [ writtenAtOf env nm | nm <- nub (map fst (findingObjects env)) ]
      `shouldBe` [(20, 66), (26, 42), (33, 24), (43, 18), (60, 5), (60, 42)]

  -- A local definition used more than once: a condition in it is reported
  -- once for each use, placed where the definition writes it (or, for a bare
  -- parameter, at the argument the use passes in). The first two decisions
  -- get a finding nothing in them deserves, at the `c` each use repeats: the
  -- limit --help states.
  it "reports a condition in a local definition used twice, once for each use" $ do
    (_, env) <- verifyJson [verifyFixture "definition-used-twice"]
    let found = findingSites env
        redundantAt sites = Just [ ("vacuous-guard", site) | site <- sites ]
        conjunct i = "body.and[" ++ show (i :: Int) ++ "]"
        alternative i = "body.and[1].or[" ++ show (i :: Int) ++ "]"
    lookup "`both qualify`" found `shouldBe` redundantAt (map conjunct [1, 3])
    lookup "`either qualifies`" found `shouldBe` redundantAt ["body.or[1]", "body.or[3]"]
    lookup "`a parameter twice`" found `shouldBe` redundantAt (map conjunct [0, 1])
    lookup "`the same call twice`" found `shouldBe` redundantAt (map conjunct [0 .. 3])
    lookup "`a name twice`" found `shouldBe` redundantAt (map conjunct [1 .. 4])
    lookup "`a LET name twice`" found `shouldBe` redundantAt (map conjunct [1 .. 4])
    lookup "`a name twice in an OR`" found `shouldBe` redundantAt (map alternative [0 .. 3])
    lookup "`a definition with no parameters twice`" found
      `shouldBe` redundantAt ["body.and[2]", "body.and[2].or[0].and[0]", "body.and[2].or[0].and[1]"]
    map (map fst . writtenAtOf env)
        [ "`both qualify`", "`either qualifies`", "`a parameter twice`", "`the same call twice`"
        , "`a name twice`", "`a LET name twice`", "`a name twice in an OR`"
        , "`a definition with no parameters twice`" ]
      `shouldBe` [[18, 18], [30, 30], [38, 38], [52, 52, 52, 52], [60, 60, 60, 60], [65, 65, 65, 65], [76, 76, 76, 76], [87, 89, 89]]

  -- An alternative the others already cover adds nothing, and is reported
  -- where it is written, under a NOT too. Alternatives that each let a case
  -- through, one covered only because the condition it sits in is itself
  -- redundant, and a condition true on its own are the controls; two
  -- alternatives that cover each other are reported at both.
  it "reports an alternative the others already cover, once, where it is written" $ do
    (_, env) <- verifyJson [verifyFixture "covered-alternatives"]
    let found = findingSites env
    lookup "absorbed" found `shouldBe` Just [("vacuous-guard", "body.or[0]")]
    lookup "`absorbed under a NOT`" found `shouldBe` Just [("vacuous-guard", "body.not.or[0]")]
    lookup "`absorbed inside a condition`" found `shouldBe` Just [("vacuous-guard", "body.and[1].or[2]")]
    lookup "`two ways in`" found `shouldBe` Just []
    lookup "`covered by the context`" found `shouldBe` Just [("vacuous-guard", "body.and[1]")]
    lookup "`a condition true on its own`" found `shouldBe` Just []
    lookup "`covering each other`" found `shouldBe` Just [("vacuous-guard", "body.or[0]"), ("vacuous-guard", "body.or[1]")]
    map fst (writtenAtOf env "absorbed") `shouldBe` [15]
    map fst (writtenAtOf env "`absorbed under a NOT`") `shouldBe` [22]
    map fst (writtenAtOf env "`absorbed inside a condition`") `shouldBe` [28]
    messagesOf env "absorbed"
      `shouldSatisfy` all ("already covered by the alternatives beside it" `isPrefixOf`)

  -- --no-coalesce-atoms makes every occurrence of a condition its own atom,
  -- and reads no call through: weaker, and documented as weaker. It can only
  -- hide findings, never invent one, and the JSON report says it was used.
  it "reports with --no-coalesce-atoms only findings the default reports, reading no call through" $
    forM_ ["unsat", "written-guards", "unfold-calls", "constants-read-through", "definition-used-twice"] \name -> do
      (_, coalesced) <- verifyJson [verifyFixture name]
      (_, separate) <- verifyJson [verifyFixture name, "--no-coalesce-atoms"]
      field "coalesceAtoms" separate `shouldBe` Just (Bool False)
      let sites e = [ (nm, s) | (nm, fs) <- findingSites e, s <- fs ]
      sites separate `shouldSatisfy` all (`elem` sites coalesced)
      summaryInt "callsReadThrough" separate `shouldBe` Just 0

  -- A decision whose body IS the literal FALSE is a constant the drafter
  -- chose, not "a requirement nobody can meet". Both spellings, `DECIDE ...
  -- IF` and `... MEANS`, are listed as constants, and the run exits 0.
  it "lists a decision whose body is the literal FALSE or TRUE as a constant, not a finding" $ do
    (code, text, serr) <- l4 ["verify", verifyFixture "constants"]
    unless (code == ExitSuccess) $
      expectationFailure ("expected exit 0, got " ++ show code ++ "\n" ++ text ++ serr)
    text `shouldSatisfy` ("3 decisions checked: no findings" `isInfixOf`)
    text `shouldSatisfy` ("constant, not checked: `the schedule applies` (FALSE), `the waiver was signed` (FALSE), `the rule is in force` (TRUE)" `isInfixOf`)
    (_, env) <- verifyJson [verifyFixture "constants"]
    [ (nm, c) | d <- decisionsIn env, Just nm <- [stringAt "name" d], Just c <- [stringAt "constant" d] ]
      `shouldBe` [ ("`the schedule applies`", "FALSE"), ("`the waiver was signed`", "FALSE"), ("`the rule is in force`", "TRUE") ]
    summaryInt "constants" env `shouldBe` Just 3
    summaryInt "analysed" env `shouldBe` Just 3
    summaryInt "skipped" env `shouldBe` Just 0
    summaryInt "findings" env `shouldBe` Just 0

  -- Only a body that IS the literal is a constant: a contradiction written
  -- out is still unsat, and a rule that reads through a constant keeps the
  -- finding the constant gives it.
  it "keeps the findings of a rule that reads through a constant, or contradicts itself" $ do
    (_, env) <- verifyJson [verifyFixture "constants-read-through"]
    let found = findingKinds env
    lookup "`false either way`" found `shouldBe` Just ["unsat"]
    lookup "`nobody can satisfy this`" found `shouldBe` Just ["unsat"]
    lookup "`needs the waiver`" found `shouldBe` Just ["unsat"]
    lookup "`x cannot matter`" found `shouldBe` Just ["unreachable-outcome"]
    lookup "`the waiver was signed`" found `shouldBe` Just []
    lookup "`the rule is in force`" found `shouldBe` Just []
    -- only a constant carries the key: a decision that reads through one is not one
    [ nm | d <- decisionsIn env, Just nm <- [stringAt "name" d], isJust (field "constant" d) ]
      `shouldBe` ["`the waiver was signed`", "`the rule is in force`"]

  -- A finding on a rule that reads through a constant names the constant,
  -- because the cause is usually intended; one is named only where it can be
  -- why: a constant of the finding's sign, read the other way round under a
  -- NOT or in the scope of an IMPLIES.
  it "names the constant a finding reads through" $ do
    (_, env) <- verifyJson [verifyFixture "constants-read-through"]
    let names nm want = case messagesOf env nm of
          [m] | want `isInfixOf` m -> pure ()
          other -> expectationFailure ("expected one finding on " ++ nm ++ " saying " ++ show want ++ ", got " ++ show other)
        namesNone nm = case messagesOf env nm of
          [m] | not ("constant" `isInfixOf` m) -> pure ()
          other -> expectationFailure ("expected one finding on " ++ nm ++ " naming no constant, got " ++ show other)
        messagesAt nm site =
          [ m | (nm', f) <- findingObjects env, nm' == nm
              , stringAt "site" f == Just site, Just m <- [stringAt "message" f] ]
    names "`needs the waiver`" "it reads through `the waiver was signed`, which is the constant FALSE"
    names "`x cannot matter`" "it reads through `the rule is in force`, which is the constant TRUE"
    namesNone "`nobody can satisfy this`"
    namesNone "`false either way`"
    -- a rule whose meaning is FALSE only once read through is not called a constant
    names "`needs the recorded waiver`" "it reads through `the waiver, as recorded`, whose meaning is FALSE"
    -- only a constant of the finding's sign is named
    names "`needs the waiver while in force`" "the constant FALSE"
    messagesOf env "`needs the waiver while in force`" `shouldSatisfy` all (not . ("constant TRUE" `isInfixOf`))
    [ m | (nm, f) <- findingObjects env, nm == "`x cannot matter, whatever the waiver`"
        , stringAt "kind" f == Just "unreachable-outcome", Just m <- [stringAt "message" f] ]
      `shouldSatisfy` \ms -> length ms == 1 && all (\m -> "the constant TRUE)" `isSuffixOf` m && not ("FALSE)" `isInfixOf` m)) ms
    -- under a NOT a constant stands for the other literal
    names "`needs the rule not in force`" "it reads through `the rule is in force`, which is the constant TRUE"
    messagesAt "`a NOT over the constant TRUE`" "body.and[1]"
      `shouldSatisfy` \ms -> length ms == 1 && not (any ("reads through" `isInfixOf`) ms)
    messagesAt "`a NOT over the constant TRUE`" "body.and[1].or[1]"
      `shouldSatisfy` \ms -> length ms == 1 && all ("which is the constant TRUE)" `isSuffixOf`) ms
    -- so does a constant in the scope of an IMPLIES
    messagesAt "`in force, and x, means x`" "body"
      `shouldSatisfy` \ms -> length ms == 1 && not (any ("reads through" `isInfixOf`) ms)
    messagesAt "`signed, or x, means x`" "body"
      `shouldSatisfy` \ms -> length ms == 1 && all ("`the waiver was signed`, which is the constant FALSE)" `isSuffixOf`) ms

  -- A rule written as DECIDE clauses is analysed as the CONSIDER it stands for.
  it "analyses a clause group, and finds in it what it finds in the CONSIDER written by hand" $ do
    (code, env) <- verifyJson [verifyFixture "clause-group"]
    code `shouldBe` ExitSuccess
    summaryInt "analysed" env `shouldBe` Just 2
    summaryInt "skipped" env `shouldBe` Just 0
    summaryInt "findings" env `shouldBe` Just 0

  -- The two forms are one rule, so they are counted alike: the same atoms,
  -- the same normal form, and a call in a clause read through as it is in
  -- the CONSIDER.
  it "counts a clause group's atoms, and reads its calls, as it does the CONSIDER written by hand" $
    forM_ [ ("clause-group", "covered", "`covered by hand`", 0)
          , ("clause-group-call", "paid", "`paid by hand`", 1)
          , ("clause-table", "`colour rule`", "`colour rule by hand`", 0)
          , ("clause-table", "`either rule`", "`either rule by hand`", 0) ] \(fixture, clauses, hand, calls) -> do
      (_, env) <- verifyJson [verifyFixture fixture]
      let stats nm =
            [ (k, v)
            | d <- decisionsIn env, stringAt "name" d == Just nm
            , k <- ["analysed", "atoms", "atomClasses", "nodes", "callsReadThrough", "callsLeftOpaque", "findings"]
            , Just v <- [field k d] ]
      length (stats clauses) `shouldBe` 7
      lookup "analysed" (stats clauses) `shouldBe` Just (Bool True)
      lookup "callsReadThrough" (stats clauses) `shouldBe` Just (Number calls)
      stats clauses `shouldBe` stats hand

  -- Reading a table's clauses as their CONSIDER comes before putting any other
  -- binding in; in the other order the shared fall-through was walked once
  -- for every branch that reached it. The bound is generous: the failure it
  -- guards against is not slow but unbounded.
  it "analyses a 25-row table of two enums in moments, as the CONSIDER written by hand" $ do
    within 60 (run Nothing ["verify", "--json", verifyFixture "clause-table-large"]) \(code, sout, _) -> do
      code `shouldBe` ExitSuccess
      env <- decodeOrFail sout
      let stats nm =
            [ (k, v)
            | d <- decisionsIn env, stringAt "name" d == Just nm
            , k <- ["analysed", "atoms", "atomClasses", "nodes", "findings"]
            , Just v <- [field k d] ]
      lookup "analysed" (stats "`table rule`") `shouldBe` Just (Bool True)
      stats "`table rule`" `shouldBe` stats "`table rule by hand`"

  -- A rule that calls a rule written as clauses too long to read through: the
  -- callee is refused on its own line, and the call is left as an atom with
  -- the reason.
  it "leaves a call to clauses too long to read through as an atom, and says why" $
    withSystemTempDirectory "l4-verify-too-long-callee" \dir -> do
      let file = dir </> "too-long-callee.l4"
      writeFile file tooLongCalleeSource
      within 60 (run Nothing ["verify", "--json", file]) \(_, sout, _) -> do
        env <- decodeOrFail sout
        let decisionNamed nm = [ d | d <- decisionsIn env, stringAt "name" d == Just nm ]
        map (field "analysed") (decisionNamed "bigrule") `shouldBe` [Just (Bool False)]
        case decisionNamed "caller" of
          [d] -> [ why | Just why <- map stringValue (arrayAt "callsLeftOpaque" d) ]
                   `shouldSatisfy` any ("too long to read through" `isInfixOf`)
          other -> expectationFailure ("expected one decision named caller, got " ++ show other)

  -- A clause group whose clauses match JUST x, a list and the like is one
  -- condition: it is not reported as clean, as there was nothing to check.
  it "says it did not analyse a clause group it could not break down" $ do
    (_, env) <- verifyJson [verifyFixture "clause-group-maybe"]
    case decisionsIn env of
      [d] -> do
        stringAt "name" d `shouldBe` Just "`flag is set`"
        field "analysed" d `shouldBe` Just (Bool False)
        stringAt "reason" d `shouldSatisfy` maybe False ("nothing in it to check" `isInfixOf`)
      other -> expectationFailure ("expected one decision, got " ++ show other)

  it "records a non-boolean DECIDE as skipped, never as clean" $
    withSystemTempDirectory "l4-verify-non-boolean" \dir -> do
      let file = dir </> "non-boolean.l4"
      writeFile file (unlines ["GIVEN x IS A NUMBER", "GIVETH A NUMBER", "DECIDE `twice` x IS x TIMES 2"])
      (_, env) <- verifyJson [file]
      summaryInt "skipped" env `shouldBe` Just 1
      summaryInt "analysed" env `shouldBe` Just 0
      (_, text, _) <- l4 ["verify", file]
      text `shouldSatisfy` ("skipped 1 decision that does not return BOOLEAN" `isInfixOf`)

  -- analysed + skipped does not total the file: a definition nested in a
  -- WHERE is a DECIDE that is not checked as a rule of its own.
  it "counts the WHERE-nested decisions it did not visit" $ do
    (_, env) <- verifyJson [verifyFixture "nested"]
    summaryInt "nestedNotVisited" env `shouldBe` Just 1

  -- A rule written as DECIDE clauses is compiled to a CONSIDER and a LET for
  -- the clauses after the first; no drafter wrote that LET. A WHERE the
  -- drafter wrote inside a clause is a nested decision.
  it "does not count what a clause group is compiled to as WHERE-nested decisions" $ do
    let nestedLine = "nested in a WHERE"
    (_, groupText, _) <- l4 ["verify", verifyFixture "clause-group"]
    groupText `shouldNotSatisfy` (nestedLine `isInfixOf`)
    (_, groupEnv) <- verifyJson [verifyFixture "clause-group"]
    summaryInt "nestedNotVisited" groupEnv `shouldBe` Just 0
    (_, whereText, _) <- l4 ["verify", verifyFixture "clause-group-where"]
    whereText `shouldSatisfy` ("1 decision nested in a WHERE was not checked on its own" `isInfixOf`)
    (_, whereEnv) <- verifyJson [verifyFixture "clause-group-where"]
    summaryInt "nestedNotVisited" whereEnv `shouldBe` Just 1
    (_, handText, _) <- l4 ["verify", verifyFixture "nested"]
    handText `shouldSatisfy` ("1 decision nested in a WHERE was not checked on its own" `isInfixOf`)

  -- The nested body is `y AND NOT y`, and `the outer one` is `x AND` it: the
  -- binding is put in place before the analysis, so the whole decision is
  -- unsatisfiable, though the inner definition is not checked on its own.
  it "reports a contradiction that a WHERE clause would hide" $ do
    (code, sout, _) <- l4 ["verify", "--json", verifyFixture "nested"]
    code `shouldBe` ExitFailure 2
    sout `shouldSatisfy` ("unsat" `isInfixOf`)

  -- Four spellings of `m AND NOT m`, three of which put a limb behind a local
  -- name, and a binding that takes arguments: all are the same rule. The
  -- control, `parameterised, consistent`, is what a substitution that
  -- dropped its arguments would falsely report.
  it "analyses a rule the same however its limbs are named" $ do
    (_, env) <- verifyJson [verifyFixture "where-transparency"]
    sort [ nm | (nm, kinds) <- findingKinds env, "unsat" `elem` kinds ]
      `shouldBe` sort ["flat", "`behind a where`", "`behind a let`", "`behind two hops`", "parameterised"]

  -- Termination: a cycle among local bindings must be detected rather than
  -- substituted. A regression here hangs, so it is bounded.
  it "terminates on recursive and mutually recursive local bindings" $
    within 60 (run Nothing ["verify", "--json", verifyFixture "where-recursive"]) \(code, _, _) ->
      code `shouldBe` ExitSuccess

  -- Two atoms are one proposition only when they are the same term. Unfolding
  -- `f a` and `f b` makes two copies of a recursive WHERE local that keep its
  -- one name; `same` is the control, whose two copies are one proposition.
  it "keeps two read-through copies of a recursive local apart, and joins two that are one" $ do
    (_, env) <- verifyJson [verifyFixture "recursive-local-copies"]
    let found = findingKinds env
    lookup "top" found `shouldBe` Just []
    lookup "same" found `shouldBe` Just ["unsat"]

  -- `the arrow is broken` asks for an exception and the offence it defeats at
  -- once, which only reading the calls through shows. Its twin over an
  -- offence that forgets the exception is the control.
  it "finds a contradiction that only appears once calls are read through" $ do
    (_, env) <- verifyJson [verifyFixture "unfold-calls"]
    let found = findingKinds env
    lookup "`the arrow is broken`" found `shouldBe` Just ["unsat"]
    lookup "`the arrow is broken in the bad encoding`" found `shouldBe` Just []
    summaryInt "callsReadThrough" env `shouldSatisfy` maybe False (> 0)

  it "reads through a call written with named arguments" $ do
    (_, env) <- verifyJson [verifyFixture "unfold-named-calls"]
    let found = findingKinds env
    lookup "`named and negated`" found `shouldBe` Just ["unsat"]
    lookup "`named and narrower`" found `shouldBe` Just []

  -- Across an import, where the rules' return types are inferred: the
  -- imported bodies are read with their own module's types.
  it "reads through calls to rules in an imported module" $ do
    (_, env) <- verifyJson [verifyFixture "unfold-imports"]
    lookup "`the arrow is broken across an import`" (findingKinds env) `shouldBe` Just ["unsat"]

  -- A call whose meaning is too large stays an opaque atom. The rule is still
  -- analysed, every other call is still read through, and the one left
  -- opaque is named, on its rule and in the summary.
  it "leaves a call opaque, and names it, when its meaning is too large" $ do
    (_, env) <- verifyJson [verifyFixture "unfold-calls", "--max-nodes", "5"]
    summaryInt "analysed" env `shouldBe` Just 5
    summaryInt "callsLeftOpaque" env `shouldBe` Just 1
    lookup "`the arrow is broken`" (findingKinds env) `shouldBe` Just []
    (_, sout, _) <- l4 ["verify", verifyFixture "unfold-calls", "--max-nodes", "5"]
    sout `shouldSatisfy` ("not read through in `the arrow is broken`: `the offence is made out`" `isInfixOf`)

  -- Termination: a recursive rule is never unfolded; and `all hold xs AND b`
  -- is two atoms, so neither conjunct is reported.
  it "terminates on a recursive rule, and invents no finding around it" $
    within 60 (run Nothing ["verify", "--json", verifyFixture "unfold-recursive"]) \(code, sout, _) -> do
      code `shouldBe` ExitSuccess
      env <- decodeOrFail sout
      summaryInt "findings" env `shouldBe` Just 0

  it "refuses a --decision that names nothing, exit 1" $ do
    (code, _, serr) <- l4 ["verify", "--decision", "no such rule", verifyFixture "clean"]
    code `shouldBe` ExitFailure 1
    serr `shouldSatisfy` ("no such rule" `isInfixOf`)

  it "quotes a condition up to a comment, and not up to a -- inside a string" $ do
    (_, sout, _) <- l4 ["verify", "--color", "never", verifyFixture "comment-in-string"]
    sout `shouldSatisfy` ("s EQUALS \"x--y\" AND b AND NOT s EQUALS \"x--y\"" `isInfixOf`)

  -- Drawn, the normal form of this rule takes 12 GB; it is counted, as far as
  -- the budget, before it is drawn.
  it "skips a rule whose normal form is past --max-nodes without building it" $
    within 4 (l4 ["verify", "--color", "never", verifyFixture "wide-alternatives"]) \(code, sout, _) -> do
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("skipped `any of the exemptions`: its normal form has more than 4096 nodes" `isInfixOf`)

  -- The findings of every fixture, as (decision, kind). A finding that
  -- appears, or goes, in any of them shows here first.
  describe "finds exactly the recorded findings" $
    forM_ verifyFindingsTable \(name, expected) ->
      it (name <> ".l4") $ do
        (code, env) <- verifyJson [verifyFixture name]
        sort (nub [ (nm, k) | (nm, kinds) <- findingKinds env, k <- kinds ]) `shouldBe` sort expected
        code `shouldBe` (if null expected then ExitSuccess else ExitFailure 2)

  commonSpec bin run "verify" (verifyFixture "dead-branch") "l4 verify"

-- | Each verify fixture, with the (decision, finding kind) pairs
-- @l4 verify --json@ reports on it.
verifyFindingsTable :: [(String, [(String, String)])]
verifyFindingsTable =
  [ ("clause-group-call", [])
  , ("clause-group-maybe", [])
  , ("clause-group-where", [])
  , ("clause-group", [])
  , ("clause-table-large", [])
  , ("clause-table", [])
  , ("clean", [])
  , ("comment-in-string", [("`odd rule`", "unsat")])
  , ("constants-read-through",
      [ ("`a NOT over the constant TRUE`", "dead-branch"), ("`a NOT over the constant TRUE`", "vacuous-guard")
      , ("`false either way`", "unsat"), ("`in force, and x, means x`", "unreachable-outcome")
      , ("`needs the recorded waiver`", "unsat"), ("`needs the rule not in force`", "unsat")
      , ("`needs the waiver while in force`", "unsat"), ("`needs the waiver`", "unsat")
      , ("`nobody can satisfy this`", "unsat"), ("`signed, or x, means x`", "dead-branch")
      , ("`signed, or x, means x`", "unreachable-outcome"), ("`the waiver, as recorded`", "unsat")
      , ("`x cannot matter, whatever the waiver`", "dead-branch")
      , ("`x cannot matter, whatever the waiver`", "unreachable-outcome")
      , ("`x cannot matter`", "unreachable-outcome") ])
  , ("constants", [])
  , ("covered-alternatives",
      [ ("`absorbed inside a condition`", "vacuous-guard"), ("`absorbed under a NOT`", "vacuous-guard")
      , ("`covered by the context`", "vacuous-guard"), ("`covering each other`", "vacuous-guard")
      , ("absorbed", "vacuous-guard") ])
  , ("dead-branch-elsewhere",
      [ ("`a condition under two NOTs`", "dead-branch"), ("`a condition under two NOTs`", "vacuous-guard")
      , ("`no dead branch in the scope`", "dead-branch"), ("`no dead branch in the scope`", "vacuous-guard")
      , ("`the dead branch is a call`", "dead-branch"), ("`the dead branch is a call`", "vacuous-guard")
      , ("`the dead branch is in the requirement`", "dead-branch")
      , ("`the dead branch is in the requirement`", "vacuous-guard")
      , ("`the dead branch is in the scope`", "dead-branch"), ("`the dead branch is in the scope`", "vacuous-guard")
      , ("`the dead branch is the call under the NOT`", "dead-branch") ])
  , ("dead-branch", [("`one limb is inoperative`", "dead-branch")])
  , ("definition-used-twice",
      [ ("`a LET name twice`", "vacuous-guard"), ("`a definition with no parameters twice`", "vacuous-guard")
      , ("`a name twice in an OR`", "vacuous-guard"), ("`a name twice`", "vacuous-guard")
      , ("`a parameter twice`", "vacuous-guard"), ("`both qualify`", "vacuous-guard")
      , ("`either qualifies`", "vacuous-guard"), ("`the same call twice`", "vacuous-guard") ])
  , ("manufactured-clauses", [])
  , ("nested", [("`the outer one`", "unsat")])
  , ("recursive-local-copies", [("same", "unsat")])
  , ("seam",
      [ ("`a requirement that adds nothing`", "unreachable-outcome")
      , ("`a rule that reaches nobody`", "vacuous-guard")
      , ("`everyone in scope is in breach`", "unreachable-outcome") ])
  , ("unfold-calls", [("`the arrow is broken`", "unsat")])
  , ("unfold-imports", [("`the arrow is broken across an import`", "unsat")])
  , ("unfold-named-calls", [("`named and negated`", "unsat")])
  , ("unfold-recursive", [])
  , ("unfold-rules", [])
  , ("unsat-requirement",
      [ ("`a requirement nobody can meet`", "unreachable-outcome"), ("`a requirement nobody can meet`", "unsat") ])
  , ("unsat", [("`nobody can satisfy this`", "unsat")])
  , ("vacuous-guard", [("`the second hurdle is not one`", "vacuous-guard")])
  , ("where-local-copies",
      [ ("`the same argument, through a local passed by name`", "unsat")
      , ("`the same argument, through a recursive local`", "unsat") ])
  , ("where-recursive", [])
  , ("wide-alternatives", [])
  , ("where-transparency",
      [ ("`behind a let`", "unsat"), ("`behind a where`", "unsat"), ("`behind two hops`", "unsat")
      , ("flat", "unsat"), ("parameterised", "unsat") ])
  , ("written-guards",
      [ ("`a hurdle in a definition`", "vacuous-guard"), ("`a hurdle in a row`", "vacuous-guard")
      , ("`a hurdle in an ELSE`", "vacuous-guard"), ("`a hurdle in an OTHERWISE`", "vacuous-guard")
      , ("`a hurdle in an alternative under a NOT`", "dead-branch"), ("`a hurdle in the requirement`", "vacuous-guard")
      , ("`a hurdle in two brackets`", "vacuous-guard"), ("`a hurdle in two parts`", "vacuous-guard")
      , ("`a hurdle inside a NOT`", "vacuous-guard"), ("`a hurdle inside a limb`", "vacuous-guard")
      , ("`a hurdle through a call`", "vacuous-guard"), ("`a hurdle through an infix call`", "vacuous-guard")
      , ("`a hurdle under a NOT in an alternative`", "vacuous-guard"), ("`a hurdle under a NOT`", "dead-branch") ])
  ]

-- | A rule written as clauses that, read through, passes the bound on what is
-- read through, and a rule that calls it. Each clause tests two MAYBE inputs
-- with patterns that bind a name, so every clause draws the ones after it
-- twice.
tooLongCalleeSource :: String
tooLongCalleeSource = unlines $
  ["GIVEN m IS A MAYBE NUMBER", "      k IS A MAYBE NUMBER", "GIVETH A BOOLEAN"]
    <> [ "DECIDE bigrule (JUST x) (JUST y) IS x GREATER THAN " <> show i <> " AND y GREATER THAN " <> show i | i <- [0 .. 10 :: Int] ]
    <> [ "DECIDE bigrule m k IS FALSE", ""
       , "GIVEN p IS A MAYBE NUMBER", "      q IS A MAYBE NUMBER", "      f IS A BOOLEAN", "GIVETH A BOOLEAN"
       , "DECIDE caller p q f IS bigrule p q OR f" ]

-- | Run @l4 verify --json@ and assert it exits 2 with a finding of this kind.
-- Both halves: exit 2 alone would be satisfied by a fixture that reports
-- something else.
expectFinding :: Runner -> [String] -> String -> IO ()
expectFinding run args kind = do
  (code, env) <- jsonRun run ("verify" : "--json" : args)
  code `shouldBe` ExitFailure 2
  unless (any ((kind `elem`) . snd) (findingKinds env)) $
    expectationFailure ("expected a " ++ show kind ++ " finding, got " ++ show (findingKinds env))

----------------------------------------------------------------------------
-- l4 coverage
----------------------------------------------------------------------------

coverageSpec :: FilePath -> Runner -> Spec
coverageSpec bin run = describe "l4 coverage" $ do
  let l4 = run Nothing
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
    sout `shouldSatisfy` ("f = Filer OF 50001, TRUE  gives 0.25  (+5 more)" `isInfixOf`)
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
    withStubSolvers [] \_ env -> do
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
                     , ([False, True], "witnessed", 6, [([("f", "Filer OF 50001, TRUE")], Just "0.25")])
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
    sout `shouldSatisfy` ("it reads an ASSUME, which a witness input cannot supply" `isInfixOf`)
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

  commonSpec bin run "coverage" (coverageFixture "varies") "l4 coverage"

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

----------------------------------------------------------------------------
-- What the three commands share: colour, and a file that cannot be checked
----------------------------------------------------------------------------

-- | The report is coloured as a reading aid only: the same words with colour
-- and without it, never in JSON, and by default only on a terminal that
-- wants it (no NO_COLOR, no TERM=dumb).
commonSpec :: FilePath -> Runner -> String -> FilePath -> String -> Spec
commonSpec bin run cmd fixture heading = do
  describe "colour" $ do
    it "colours the report with --color always, even with NO_COLOR set, in the words of --color never" $ do
      env <- envWith [("NO_COLOR", "1")]
      (code, coloured, _) <- run (Just env) [cmd, fixture, "--color", "always"]
      (code', plain, _) <- run Nothing [cmd, fixture, "--color", "never"]
      coloured `shouldSatisfy` ("\ESC[" `isInfixOf`)
      stripEscapes coloured `shouldBe` plain
      code `shouldBe` code'

    it "writes no escape codes with --color never, nor by default when its output is not a terminal" $ do
      (_, plain, _) <- run Nothing [cmd, fixture, "--color", "never"]
      (_, piped, _) <- run Nothing [cmd, fixture]
      plain `shouldNotSatisfy` ("\ESC" `isInfixOf`)
      piped `shouldBe` plain

    it "never colours --json, even with --color always" $ do
      (_, sout, _) <- run Nothing [cmd, "--json", fixture, "--color", "always"]
      sout `shouldNotSatisfy` ("\ESC" `isInfixOf`)
      _ <- decodeOrFail sout
      pure ()

    it "colours a terminal by default, unless NO_COLOR is set to something or TERM is dumb" $
      onTerminal bin \onTty -> do
        parent <- getEnvironment
        let base = [ kv | kv@(k, _) <- parent, k `notElem` ["TERM", "NO_COLOR"] ]
            withTerm term extra = ("TERM", term) : extra <> base
        control <- onTty (withTerm "xterm" []) [cmd, fixture]
        unless (heading `isInfixOf` control) $
          pendingWith ("could not run l4 on a pseudo-terminal here; it printed: " <> show control)
        control `shouldSatisfy` ("\ESC[" `isInfixOf`)
        emptyNoColor <- onTty (withTerm "xterm" [("NO_COLOR", "")]) [cmd, fixture]
        emptyNoColor `shouldSatisfy` ("\ESC[" `isInfixOf`)
        noColor <- onTty (withTerm "xterm" [("NO_COLOR", "1")]) [cmd, fixture]
        noColor `shouldSatisfy` (heading `isInfixOf`)
        noColor `shouldNotSatisfy` ("\ESC[" `isInfixOf`)
        dumb <- onTty (withTerm "dumb" []) [cmd, fixture]
        dumb `shouldSatisfy` (heading `isInfixOf`)
        dumb `shouldNotSatisfy` ("\ESC[" `isInfixOf`)

    it "refuses a --color it does not know, exit 1" $ do
      (code, _, serr) <- run Nothing [cmd, fixture, "--color", "sometimes"]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("expected auto, always or never" `isInfixOf`)

  describe "a file it cannot check" $ do
    it "exits 1 on a file that does not type-check, showing why" $
      cannotCheck typeErrorFixture "type-mismatch"

    it "exits 1 on a file that does not parse, showing why" $
      cannotCheck parseErrorFixture "syntax-error"
 where
  cannotCheck file diagnostic = do
    (code, sout, serr) <- run Nothing [cmd, file]
    code `shouldBe` ExitFailure 1
    serr `shouldSatisfy` ("could not be checked" `isInfixOf`)
    (sout <> serr) `shouldSatisfy` (diagnostic `isInfixOf`)
    serr `shouldNotSatisfy` ("BadDependency" `isInfixOf`)
    (jcode, jout, jerr) <- run Nothing [cmd, "--json", file]
    jcode `shouldBe` ExitFailure 1
    jout `shouldNotSatisfy` ("\"ok\":true" `isInfixOf`)
    jerr `shouldNotSatisfy` ("BadDependency" `isInfixOf`)

-- | Text with its SGR escape codes taken out.
stripEscapes :: String -> String
stripEscapes = \case
  '\ESC' : '[' : rest -> stripEscapes (drop 1 (dropWhile (/= 'm') rest))
  c : rest -> c : stripEscapes rest
  [] -> []

-- | Run the body with a way to run l4 on a pseudo-terminal, with this
-- environment, through @script@: the standard output of what it printed
-- there. Pending where there is no @script@ to do it with.
onTerminal :: FilePath -> (([(String, String)] -> [String] -> IO String) -> IO ()) -> IO ()
onTerminal bin body = do
  mscript <- findExecutable "script"
  case (mscript, Info.os) of
    (Just script, "darwin") -> body (viaScript (\args -> proc script (["-q", "/dev/null", bin] <> args)))
    (Just script, "linux") -> body (viaScript (\args -> proc script ["-qec", unwords (map shellQuote (bin : args)), "/dev/null"]))
    _ -> pendingWith "no `script` here to run l4 on a pseudo-terminal with"
 where
  shellQuote s = "'" <> concatMap (\c -> if c == '\'' then "'\\''" else [c]) s <> "'"
  viaScript mk childEnv args = do
    let cp = (mk args)
          { Process.std_in = CreatePipe, Process.std_out = CreatePipe, Process.std_err = CreatePipe
          , Process.env = Just childEnv }
    result <- timeout (60 * 1000000) $ withCreateProcess cp \_ mout merr ph -> case (mout, merr) of
      (Just hout, Just herr) -> do
        hSetBinaryMode hout True
        hSetBinaryMode herr True
        errVar <- newEmptyMVar
        reader <- forkIO (BS.hGetContents herr >>= putMVar errVar)
        outBytes <- BS.hGetContents hout `onException` killThread reader
        _ <- takeMVar errVar `onException` killThread reader
        _ <- waitForProcess ph
        pure (T.unpack (TE.decodeUtf8Lenient outBytes))
      _ -> pure ""
    maybe (expectationFailure "l4 did not finish within 60 s on a pseudo-terminal" >> pure "") pure result

----------------------------------------------------------------------------
-- Solvers
----------------------------------------------------------------------------

-- | Run the body only when z3 can be found, as @l4 prove@ finds it
-- (@Z3_EXE@, then @z3@ on @PATH@). Without one it is PENDING, never passed;
-- with @Z3_CHECK_REQUIRED=1@ a missing z3 fails the test.
withZ3 :: IO () -> IO ()
withZ3 = withSolver "z3" "Z3_EXE" "Z3_CHECK_REQUIRED"

-- | As 'withZ3', for cvc5 (@CVC5_EXE@, @CVC5_CHECK_REQUIRED@).
withCvc5 :: IO () -> IO ()
withCvc5 = withSolver "cvc5" "CVC5_EXE" "CVC5_CHECK_REQUIRED"

withSolver :: String -> String -> String -> IO () -> IO ()
withSolver name var requiredVar act = do
  configured <- lookupEnv var
  found <- case configured of
    Just p | not (null p) -> doesFileExist p
    _ -> isJust <$> findExecutable name
  required <- lookupEnv requiredVar
  if found
    then act
    else
      if required == Just "1"
        then expectationFailure (requiredVar <> "=1, but no " <> name <> " was found (set " <> var <> " or put " <> name <> " on PATH)")
        else pendingWith ("skipped: " <> name <> " not found (set " <> var <> " or put " <> name <> " on PATH); no verdict was measured")

-- | What a stub solver does with a script.
data StubReply
  = Says String Int
    -- ^ print this, then exit with this status
  | Hangs
    -- ^ never answer, so that the driver's --timeout fires
  | ByPosition [(String, StubReply)] StubReply
    -- ^ the reply paired with the first text the script contains, else the
    -- last; a script's first line names its #ASSERT's position, so
    -- @"f.l4:7:"@ picks the obligation on line 7

-- | Run the body with stub solvers on a @PATH@ of their own.
--
-- Each stub is a POSIX shell script named for the solver it stands in for. It
-- answers @--version@ with @stub-NAME version 0@, adding a line to
-- @DIR/NAME.version@ each time; asked anything else, it keeps the script it
-- was given in @DIR/NAME.in@, adds it to @DIR/NAME.all@, and keeps its
-- arguments in @DIR/NAME.args@, then replies. So @DIR/NAME.in@ exists exactly
-- when that solver was asked about an obligation, and @DIR/NAME.version@
-- exactly when it was started at all.
--
-- The body gets DIR and the child's environment, in which @PATH@ is the stubs'
-- directory alone and @Z3_EXE@ and @CVC5_EXE@ are unset: no solver installed
-- on this machine can answer in a stub's place. A stub runs only @/bin/cat@
-- and @/bin/sleep@, by absolute path, for the same reason.
withStubSolvers :: [(String, StubReply)] -> (FilePath -> [(String, String)] -> IO ()) -> IO ()
withStubSolvers stubs body
  | Info.os == "mingw32" = pendingWith "the stub solvers are POSIX shell scripts"
  | otherwise = withSystemTempDirectory "l4-prove-stubs" \dir -> do
      let stubBin = dir </> "bin"
      createDirectory stubBin
      forM_ stubs \(name, reply) -> writeStub dir (stubBin </> name) name reply
      parent <- getEnvironment
      body dir (("PATH", stubBin) : [ kv | kv@(k, _) <- parent, k `notElem` ["PATH", "Z3_EXE", "CVC5_EXE"] ])

writeStub :: FilePath -> FilePath -> String -> StubReply -> IO ()
writeStub dir path name reply = do
  let record ext = "'" <> (dir </> name) <> ext <> "'"
  writeFile path $ unlines $
    [ "#!/bin/sh"
    , "if [ \"$1\" = \"--version\" ]; then echo started >> " <> record ".version"
        <> "; echo 'stub-" <> name <> " version 0'; exit 0; fi"
    , "printf '%s\\n' \"$*\" > " <> record ".args"
    , "last=; for a in \"$@\"; do last=$a; done"
    , "if [ -n \"$last\" ] && [ -f \"$last\" ]; then /bin/cat \"$last\" > " <> record ".in"
        <> "; else /bin/cat > " <> record ".in" <> "; fi"
    , "/bin/cat " <> record ".in" <> " >> " <> record ".all"
    , "script=$(/bin/cat " <> record ".in" <> ")"
    ]
    <> replyLines reply
  p <- getPermissions path
  setPermissions path (setOwnerExecutable True p)
 where
  replyLines = \case
    Says text code -> ["/bin/cat <<'L4_STUB_END'", text, "L4_STUB_END", "exit " <> show code]
    Hangs -> ["exec /bin/sleep 60"]
    ByPosition cases fallback ->
      ["case \"$script\" in"]
        <> concat [ ("  *'" <> pat <> "'*)") : replyLines r <> ["  ;;"] | (pat, r) <- cases ]
        <> ["  *)"] <> replyLines fallback <> ["  ;;", "esac"]

-- | Was this stub asked about an obligation?
wasAsked :: FilePath -> String -> IO Bool
wasAsked dir name = doesFileExist (dir </> name <> ".in")

-- | How many times this stub was started to give its version.
timesStarted :: FilePath -> String -> IO Int
timesStarted dir name = countLines (dir </> name <> ".version") (const True)

-- | How many obligations this stub was asked about.
timesAsked :: FilePath -> String -> IO Int
timesAsked dir name = countLines (dir </> name <> ".all") ("(check-sat)" `isPrefixOf`)

countLines :: FilePath -> (String -> Bool) -> IO Int
countLines path p = do
  there <- doesFileExist path
  if there then length . filter p . lines <$> readUtf8 path else pure 0

----------------------------------------------------------------------------
-- Reading the reports
----------------------------------------------------------------------------

-- | The lines of an @l4 prove@ text report that belong to the @#ASSERT@ on
-- this line of the fixture: its row (verdict, line:column, the assertion),
-- and the indented lines under it.
rowFor :: Int -> String -> [String]
rowFor n sout = case break isRow (lines sout) of
  (_, r : rest) -> r : takeWhile ("          " `isPrefixOf`) rest
  _ -> []
 where
  isRow l = case words l of
    _ : loc : "#ASSERT" : _ -> (show n <> ":") `isPrefixOf` loc
    _ -> False

verdictOf :: Int -> String -> String
verdictOf n sout = case rowFor n sout of
  r : _ -> takeWhile (/= ' ') (dropWhile (== ' ') r)
  [] -> "<no row for line " <> show n <> ">"

-- | The lines under an @#ASSERT@'s row, without their indent.
detailsOf :: Int -> String -> [String]
detailsOf n sout = map (dropWhile (== ' ')) (drop 1 (rowFor n sout))

-- | Each decision in an @l4 verify@ JSON report, with the kinds of its
-- findings, in report order. A decision that was not analysed has none.
findingKinds :: Value -> [(String, [String])]
findingKinds env = [ (nm, map fst sites) | (nm, sites) <- findingSites env ]

-- | Each decision in an @l4 verify@ JSON report, with the kind and site of
-- each of its findings, in report order.
findingSites :: Value -> [(String, [(String, String)])]
findingSites env =
  [ (nm, [ (k, s) | f <- arrayAt "findings" d, Just k <- [stringAt "kind" f], Just s <- [stringAt "site" f] ])
  | d <- decisionsIn env, Just nm <- [stringAt "name" d] ]

-- | Every finding object in an @l4 verify@ JSON report, with the name of its
-- decision.
findingObjects :: Value -> [(String, Value)]
findingObjects env =
  [ (nm, f) | d <- decisionsIn env, Just nm <- [stringAt "name" d], f <- arrayAt "findings" d ]

-- | Where each finding of a decision is written in the source, as
-- (line, column), for the findings that say.
writtenAtOf :: Value -> String -> [(Int, Int)]
writtenAtOf env nm =
  [ (line, col)
  | (nm', f) <- findingObjects env, nm' == nm
  , Just w <- [field "writtenAt" f], Just line <- [intAt "line" w], Just col <- [intAt "column" w] ]

messagesOf :: Value -> String -> [String]
messagesOf env nm = [ m | (nm', f) <- findingObjects env, nm' == nm, Just m <- [stringAt "message" f] ]

decisionsIn :: Value -> [Value]
decisionsIn = arrayAt "decisions"

summaryInt :: String -> Value -> Maybe Int
summaryInt k env = field "summary" env >>= intAt k

----------------------------------------------------------------------------
-- Running, and JSON
----------------------------------------------------------------------------

-- | This process's environment with these variables set.
envWith :: [(String, String)] -> IO [(String, String)]
envWith extra = do
  parent <- getEnvironment
  pure (extra <> [ kv | kv@(k, _) <- parent, k `notElem` map fst extra ])

-- | Run, and give up after so many seconds, failing the test: for a command
-- that, when it regresses, never answers at all.
within :: Int -> IO (ExitCode, String, String) -> ((ExitCode, String, String) -> IO ()) -> IO ()
within secs act check = do
  r <- timeout (secs * 1000000) act
  case r of
    Nothing -> expectationFailure ("did not finish within " <> show secs <> " s")
    Just result -> check result

-- | Run and read standard output as a JSON report.
jsonRun :: Runner -> [String] -> IO (ExitCode, Value)
jsonRun run = jsonRunWith run Nothing

jsonRunWith :: Runner -> Maybe [(String, String)] -> [String] -> IO (ExitCode, Value)
jsonRunWith run env args = do
  (code, sout, serr) <- run env args
  case decodeJson sout of
    Right v -> pure (code, v)
    Left e -> do
      expectationFailure ("JSON parse failed: " <> e <> "\nstdout:\n" <> sout <> "\nstderr:\n" <> serr)
      pure (code, Null)

decodeOrFail :: String -> IO Value
decodeOrFail sout = case decodeJson sout of
  Right v -> pure v
  Left e -> do
    expectationFailure ("JSON parse failed: " <> e <> "\nstdout:\n" <> sout)
    pure Null

-- | Decode as UTF-8, not byte by byte: a name in a report can be any text.
decodeJson :: String -> Either String Value
decodeJson = eitherDecode . BSL.fromStrict . TE.encodeUtf8 . T.pack

field :: String -> Value -> Maybe Value
field k = \case
  Object o -> KeyMap.lookup (Key.fromString k) o
  _ -> Nothing

stringValue :: Value -> Maybe String
stringValue = \case
  String t -> Just (T.unpack t)
  _ -> Nothing

stringAt :: String -> Value -> Maybe String
stringAt k v = field k v >>= stringValue

intAt :: String -> Value -> Maybe Int
intAt k v = case field k v of
  Just (Number n) -> Just (round n)
  _ -> Nothing

arrayAt :: String -> Value -> [Value]
arrayAt k v = case field k v of
  Just (Array xs) -> toList xs
  _ -> []

-- | The string members of an object, by name.
objectStrings :: Value -> [(String, String)]
objectStrings = \case
  Object o -> [ (Key.toString k, T.unpack t) | (k, String t) <- KeyMap.toList o ]
  _ -> []

-- | Read a file as UTF-8 whatever the locale.
readUtf8 :: FilePath -> IO String
readUtf8 path = T.unpack . TE.decodeUtf8Lenient <$> BS.readFile path
