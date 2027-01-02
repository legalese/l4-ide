-- | Black-box tests for @l4 prove@: the verdict per @#ASSERT@, the replayed
-- counterexample, the coverage line, and the exit status a CI job reads.
--
-- The assertions are on VERDICTS and on the values in a counterexample, never
-- on the solver's own text, which differs between z3 versions.
--
-- Every test that needs a solver goes through 'withZ3'. Without one it is
-- reported PENDING (@skipped: z3 not found@), never passed; with
-- @Z3_CHECK_REQUIRED=1@, which the CI Haskell job sets, a missing solver fails
-- the test instead. The @--emit-smt@ tests need no solver at all: the
-- emitted text can be checked with none installed.
--
-- The second solver (smucclaw/l4-ide#1098) is tested twice over. Stub solvers,
-- copies of @l4-solver-stub@ that this suite tells what to answer, decide what
-- each solver says, so the order of asking, the timeout, the reading of a cvc5
-- model and the report are pinned on every machine, Windows too, whatever is
-- installed ('withStubSolvers').
-- The tests that need the real cvc5 go through 'withCvc5', which reports them
-- PENDING when it is absent, as 'withZ3' does for z3.
module CliTest.Prove (spec, fixtures, withStubSolvers) where

import Control.Concurrent (threadDelay)
import Control.Exception (IOException, onException, try)
import Control.Monad (forM_, unless, void, when)
import Data.Aeson (Value (..))
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import Data.List (isInfixOf, isPrefixOf, sort)
import Data.Maybe (listToMaybe)
import Data.Time.Clock (diffUTCTime, getCurrentTime)
import System.Directory
  ( copyFile, createDirectory, createDirectoryIfMissing, createFileLink, doesFileExist, exeExtension, findExecutable
  , getPermissions, listDirectory, makeAbsolute, setOwnerExecutable, setPermissions )
import System.Environment (lookupEnv)
import System.Exit (ExitCode (..))
import System.FilePath (takeFileName, (<.>), (</>))
import System.Info (os)
import System.IO.Temp (withSystemTempDirectory)
import System.Process
  ( CreateProcess (..), StdStream (..), callProcess, getPid, getProcessExitCode, proc
  , readCreateProcessWithExitCode, readProcessWithExitCode, withCreateProcess )
import System.Timeout (timeout)
import Test.Hspec

import CliTest.Common hiding (cleanFixture, runL4, runL4In, runL4WithEnv, runL4WithEnvExtra)
import qualified CliTest.Common as Common
import CliTest.HangupHeard (withHangupHeard)
import CliTest.Report (arrayAt, decodeOrFail, envWithPath, field, intAt, jsonRun, reportSpec, runner, stringAt, within)
import CliTest.StubReply (StubReply (..))

-- | The runners of "CliTest.Common", with LF newlines on every platform
-- ('unixNewlines'): these tests read the report line by line.
runL4 :: FilePath -> [String] -> IO Output
runL4 bin args = unixOutput <$> Common.runL4 bin args

runL4WithEnv :: Maybe [(String, String)] -> FilePath -> [String] -> IO Output
runL4WithEnv menv bin args = unixOutput <$> Common.runL4WithEnv menv bin args

runL4WithEnvExtra :: [(String, String)] -> FilePath -> [String] -> IO Output
runL4WithEnvExtra extra bin args = unixOutput <$> Common.runL4WithEnvExtra extra bin args

runL4In :: Maybe FilePath -> Maybe [(String, String)] -> FilePath -> [String] -> IO Output
runL4In mcwd menv bin args = unixOutput <$> Common.runL4In mcwd menv bin args

numbersFixture, recordsFixture, integersFixture, sameLineFixture, assumedFixture,
  collideFixture, localsFixture, decidedFailFixture, exactFixture, hashNameFixture, lazyFieldFixture,
  secondHoldsFixture, secondFailsFixture, floorMonotoneFixture, secondMixedFixture, twinModelFixture,
  fieldReadFixture, ctorNamesFixture, throughRuleFixture, nestedSectionFixture, importedAssumeFixture, refundFixture,
  typecheckErrorFixture, cleanFixture, nestedDeepFixture, noValuesFixture, dupFieldFixture, sameFieldFixture, lazySubjectFixture, lazyEqualsFixture, raisesFixture, circularLocalsFixture, operatorsFixture, localsChainFixture, lazySubpatternFixture,
  roundsFixture, bandsFixture, localsSharedFixture, wideEqualsFixture, deepEqualsFixture, unusedLocalsFixture, refuseExitFixture, localsTrickyFixture, raisingFieldFixture, noValueFieldFixture,
  sampleLiteralsFixture, sampleDiagonalFixture, sampleDeepFixture, sampleBigArmFixture, sampleWideFixture,
  sampleEqualInputsFixture, sampleFirstLiteralFixture, sampleManyLiteralsFixture, sampleOptionsFixture, sampleBudgetArmFixture,
  nestedConsiderFixture, doublingFixture, unknownsFixture, lazyArgumentFixture, recursionFixture, everyLengthFixture, saysNothingFixture, refusesFixture, firstStopFixture, valuesFixture, partsFixture, everyRuleFixture, unreadFieldFixture, textFunctionsFixture, deepRecordsCostFixture, deepDagCostFixture, choiceOfChoicesCostFixture,
  sampleUpperLiteralFixture, sampleRecordsFixture, sampleRecordsBareFixture, sampleCtorsFixture,
  assumedRightFixture, refuseFixture, noAnswerInsideFixture, textsInOrderFixture, refusesFirstFixture, typeWithoutEndFixture, endlessFixture, endlessImportFixture, sampleDatesFixture :: FilePath
assumedRightFixture  = fixtureDir </> "prove" </> "assumed-right.l4"
refuseFixture        = fixtureDir </> "prove" </> "refuse.l4"
numbersFixture       = fixtureDir </> "prove" </> "numbers.l4"
recordsFixture       = fixtureDir </> "prove" </> "records.l4"
unknownsFixture      = fixtureDir </> "prove" </> "unknowns.l4"
lazyArgumentFixture  = fixtureDir </> "prove" </> "lazy-argument.l4"
recursionFixture     = fixtureDir </> "prove" </> "recursion.l4"
everyLengthFixture   = fixtureDir </> "prove" </> "every-length.l4"
saysNothingFixture   = fixtureDir </> "prove" </> "says-nothing.l4"
refusesFixture       = fixtureDir </> "prove" </> "refuses.l4"
firstStopFixture     = fixtureDir </> "prove" </> "first-stop.l4"
valuesFixture        = fixtureDir </> "prove" </> "values.l4"
partsFixture         = fixtureDir </> "prove" </> "parts.l4"
everyRuleFixture     = fixtureDir </> "prove" </> "every-rule.l4"
unreadFieldFixture   = fixtureDir </> "prove" </> "unread-field.l4"
textFunctionsFixture = fixtureDir </> "prove" </> "text-functions.l4"
integersFixture      = fixtureDir </> "prove" </> "integers.l4"
collideFixture       = fixtureDir </> "prove" </> "collide.l4"
localsFixture        = fixtureDir </> "prove" </> "locals.l4"
decidedFailFixture   = fixtureDir </> "prove" </> "decided-fail.l4"
exactFixture         = fixtureDir </> "prove" </> "exact.l4"
hashNameFixture      = fixtureDir </> "prove" </> "hash-name.l4"
lazyFieldFixture     = fixtureDir </> "prove" </> "lf2.l4"
sameLineFixture      = fixtureDir </> "prove" </> "same-line.l4"
assumedFixture       = fixtureDir </> "assert-assumed.l4"
secondHoldsFixture   = fixtureDir </> "prove" </> "second-holds.l4"
secondFailsFixture   = fixtureDir </> "prove" </> "second-fails.l4"
floorMonotoneFixture = fixtureDir </> "prove" </> "floor-monotone.l4"
secondMixedFixture   = fixtureDir </> "prove" </> "second-mixed.l4"

-- | Rules that go past a limit of the evaluator, and a claim about a month of a million.
evalLimitFixture, evalLimitAfterFixture, trialLimitFixture, datesBigMonthFixture :: FilePath
evalLimitFixture      = fixtureDir </> "prove" </> "eval-limit.l4"
evalLimitAfterFixture = fixtureDir </> "prove" </> "eval-limit-after.l4"
trialLimitFixture     = fixtureDir </> "prove" </> "trial-limit.l4"
datesBigMonthFixture  = fixtureDir </> "prove" </> "dates-big-month.l4"
twinModelFixture     = fixtureDir </> "prove" </> "twin-model.l4"
fieldReadFixture     = fixtureDir </> "prove" </> "field-read.l4"
ctorNamesFixture     = fixtureDir </> "prove" </> "ctor-names.l4"
throughRuleFixture   = fixtureDir </> "prove" </> "through-a-rule.l4"
nestedSectionFixture = fixtureDir </> "prove" </> "nested-section.l4"
importedAssumeFixture = fixtureDir </> "prove" </> "imports" </> "main.l4"
refundFixture        = fixtureDir </> "prove" </> "refund.l4"
typecheckErrorFixture = fixtureDir </> "typecheck-error.l4"
cleanFixture         = fixtureDir </> "clean.l4"
nestedDeepFixture    = fixtureDir </> "prove" </> "nested-deep.l4"
noValuesFixture      = fixtureDir </> "prove" </> "no-values.l4"
dupFieldFixture      = fixtureDir </> "prove" </> "dup-field.l4"
sameFieldFixture     = fixtureDir </> "prove" </> "same-field" </> "main.l4"
lazySubjectFixture   = fixtureDir </> "prove" </> "lazy-subject.l4"
lazyEqualsFixture    = fixtureDir </> "prove" </> "lazy-equals.l4"
raisesFixture        = fixtureDir </> "prove" </> "raises.l4"
circularLocalsFixture = fixtureDir </> "prove" </> "circular-locals.l4"
operatorsFixture     = fixtureDir </> "prove" </> "operators.l4"
localsChainFixture   = fixtureDir </> "prove" </> "locals-chain.l4"
lazySubpatternFixture = fixtureDir </> "prove" </> "lazy-subpattern.l4"
roundsFixture        = fixtureDir </> "prove" </> "rounds.l4"
bandsFixture         = fixtureDir </> "prove" </> "bands.l4"
localsSharedFixture  = fixtureDir </> "prove" </> "locals-shared.l4"
wideEqualsFixture    = fixtureDir </> "prove" </> "wide-equals.l4"
deepEqualsFixture    = fixtureDir </> "prove" </> "deep-equals.l4"
unusedLocalsFixture  = fixtureDir </> "prove" </> "unused-locals.l4"
refuseExitFixture    = fixtureDir </> "prove" </> "refuse-exit.l4"
localsTrickyFixture  = fixtureDir </> "prove" </> "locals-tricky.l4"
raisingFieldFixture  = fixtureDir </> "prove" </> "raising-field.l4"
noValueFieldFixture  = fixtureDir </> "prove" </> "novalue-field.l4"
sampleLiteralsFixture = fixtureDir </> "prove" </> "sample-literals.l4"
sampleDiagonalFixture = fixtureDir </> "prove" </> "sample-diagonal.l4"
sampleDeepFixture    = fixtureDir </> "prove" </> "sample-deep.l4"
sampleBigArmFixture  = fixtureDir </> "prove" </> "sample-bigarm.l4"
sampleWideFixture    = fixtureDir </> "prove" </> "sample-wide.l4"
sampleEqualInputsFixture = fixtureDir </> "prove" </> "sample-equal-inputs.l4"
sampleFirstLiteralFixture = fixtureDir </> "prove" </> "sample-first-literal.l4"
sampleManyLiteralsFixture = fixtureDir </> "prove" </> "sample-many-literals.l4"
sampleOptionsFixture = fixtureDir </> "prove" </> "sample-options.l4"
sampleBudgetArmFixture = fixtureDir </> "prove" </> "sample-budget-arm.l4"
sampleUpperLiteralFixture = fixtureDir </> "prove" </> "sample-upper-literal.l4"
sampleRecordsFixture = fixtureDir </> "prove" </> "sample-records.l4"
sampleRecordsBareFixture = fixtureDir </> "prove" </> "sample-records-bare.l4"
sampleCtorsFixture = fixtureDir </> "prove" </> "sample-ctors.l4"
nestedConsiderFixture = fixtureDir </> "prove" </> "nested-consider.l4"
doublingFixture = fixtureDir </> "prove" </> "doubling.l4"
tooLargeListFixture, textNamesFixture, requestsFixture :: FilePath
-- not in the folder of the others: a solver may or may not answer it in time, so
-- no two runs of it are compared
tooLargeListFixture = fixtureDir </> "prove-too-large.l4"

-- | What holds of every date there is, and what only seems to.
datesFixture :: FilePath
datesFixture = fixtureDir </> "prove" </> "dates.l4"

ownDatesFixture, clockFixture, momentsFixture :: FilePath
momentsFixture = fixtureDir </> "prove" </> "moments.l4"
ownDatesFixture = fixtureDir </> "prove" </> "own-dates.l4"
clockFixture = fixtureDir </> "prove" </> "clock.l4"
textNamesFixture = fixtureDir </> "prove" </> "text-names.l4"
requestsFixture = fixtureDir </> "requests.l4"
deepRecordsCostFixture = fixtureDir </> "prove" </> "deep-records-cost.l4"
deepDagCostFixture = fixtureDir </> "prove" </> "deep-dag-cost.l4"
choiceOfChoicesCostFixture = fixtureDir </> "prove" </> "choice-of-choices-cost.l4"
noAnswerInsideFixture = fixtureDir </> "prove" </> "no-answer-inside.l4"
textsInOrderFixture = fixtureDir </> "prove" </> "texts-in-order.l4"
refusesFirstFixture = fixtureDir </> "prove" </> "refuses-before-dividing.l4"
typeWithoutEndFixture = fixtureDir </> "prove" </> "type-without-end.l4"
-- not in "prove", whose files are also run through the editor
endlessFixture = fixtureDir </> "prove-endless.l4"
endlessImportFixture = fixtureDir </> "prove-endless-import.l4"
sampleDatesFixture = fixtureDir </> "prove" </> "sample-dates.l4"
datesMonthBelowOneFixture :: FilePath
datesMonthBelowOneFixture = fixtureDir </> "prove" </> "dates-month-below-one.l4"

fixtures :: [FilePath]
fixtures = [numbersFixture, recordsFixture, integersFixture, sameLineFixture, assumedFixture
           , collideFixture, localsFixture, decidedFailFixture, exactFixture, hashNameFixture, lazyFieldFixture
           , secondHoldsFixture, secondFailsFixture, floorMonotoneFixture, secondMixedFixture, twinModelFixture
           , fieldReadFixture, ctorNamesFixture, throughRuleFixture, nestedSectionFixture, importedAssumeFixture, refundFixture
           , typecheckErrorFixture, cleanFixture, nestedDeepFixture, noValuesFixture, dupFieldFixture, sameFieldFixture, lazySubjectFixture, lazyEqualsFixture, raisesFixture, circularLocalsFixture, operatorsFixture, localsChainFixture, lazySubpatternFixture
           , roundsFixture, bandsFixture, localsSharedFixture, wideEqualsFixture, deepEqualsFixture, unusedLocalsFixture, refuseExitFixture, localsTrickyFixture, raisingFieldFixture, noValueFieldFixture
           , sampleLiteralsFixture, sampleDiagonalFixture, sampleDeepFixture, sampleBigArmFixture, sampleWideFixture
           , sampleEqualInputsFixture, sampleFirstLiteralFixture, sampleManyLiteralsFixture, sampleOptionsFixture, sampleBudgetArmFixture
           , sampleUpperLiteralFixture, sampleRecordsFixture, sampleRecordsBareFixture, sampleCtorsFixture
           , nestedConsiderFixture, doublingFixture, unknownsFixture, lazyArgumentFixture, recursionFixture, everyLengthFixture, saysNothingFixture, refusesFixture, firstStopFixture, valuesFixture, partsFixture, everyRuleFixture, unreadFieldFixture, textFunctionsFixture, deepRecordsCostFixture, deepDagCostFixture, choiceOfChoicesCostFixture
           , fixtureDir </> "prove" </> "same-field" </> "one.l4", fixtureDir </> "prove" </> "same-field" </> "two.l4"
           , fixtureDir </> "prove" </> "imports" </> "limits.l4", assumedRightFixture, refuseFixture
           , noAnswerInsideFixture, textsInOrderFixture, refusesFirstFixture, typeWithoutEndFixture, endlessFixture, endlessImportFixture, sampleDatesFixture
           , tooLargeListFixture, textNamesFixture, requestsFixture, datesFixture, datesMonthBelowOneFixture]

-- | The lines of a run's report that belong to the @#ASSERT@ on this line of
-- the fixture: its row (verdict, line:column, the assertion), and the
-- indented lines under it.
rowFor :: Int -> String -> [String]
rowFor n sout =
  case break isRow (lines sout) of
    (_, r : rest) -> r : takeWhile ("          " `isPrefixOf`) rest
    _ -> []
 where
  isRow l = case words l of
    -- an #ASSERT, or a rule under --all
    _ : loc : c : _ | c == "#ASSERT" || "`" `isPrefixOf` c -> (show n <> ":") `isPrefixOf` loc
    _ -> False

-- | How many sample points the evaluator checked a proof at, for the
-- @#ASSERT@ on this line, from a run's JSON report: a number the text report
-- leaves out.
pointsAt :: Int -> Value -> Maybe Int
pointsAt n json =
  listToMaybe [ p | a <- arrayAt "assertions" json, intAt "line" a == Just n, Just p <- [intAt "samplePointsChecked" a] ]

-- | A run's JSON report.
proveJson :: FilePath -> Maybe [(String, String)] -> FilePath -> IO Value
proveJson bin menv fixture = do
  Output _ sout _ <- runL4WithEnv menv bin ["prove", "--solver-first", "--json", fixture]
  decodeOrFail sout

-- | The lines under an @#ASSERT@'s row, without their indent.
detailsOf :: Int -> String -> [String]
detailsOf n sout = map (dropWhile (== ' ')) (drop 1 (rowFor n sout))

verdictOf :: Int -> String -> String
verdictOf n sout = case rowFor n sout of
  (r : _) -> takeWhile (/= ' ') (dropWhile (== ' ') r)
  [] -> "<no row for line " <> show n <> ">"

----------------------------------------------------------------------------
-- Stub solvers, and the real cvc5
----------------------------------------------------------------------------

-- | What cvc5 and z3 print for `unsat`: the answer, and then the error a solver
-- gives for the script's closing get-value (on standard output, exit status 0).
stubUnsat :: StubReply
stubUnsat = Says "unsat\n(error \"cannot get value unless after a SAT or UNKNOWN response.\")" 0

-- | Run the body with stub solvers on a @PATH@ of their own.
--
-- Each stub is a copy of @l4-solver-stub@, named for the solver it stands in
-- for, in @DIR/bin@, and answers as its reply here says (see the stub's own
-- module, @tests-cli/solver-stub/SolverStub.hs@). It answers @--version@ with
-- @stub-NAME version 0@, adding a line to @DIR/NAME.version@ each time; asked
-- anything else, it keeps the script it was given in @DIR/NAME.in@, adds it
-- to @DIR/NAME.all@, and keeps its arguments in @DIR/NAME.args@, then replies.
-- So @DIR/NAME.in@ exists exactly when that solver was asked about an
-- obligation, and @DIR/NAME.version@ exactly when it was started at all.
--
-- The body gets DIR and the child's environment, in which @PATH@ is the stubs'
-- directory ALONE and @Z3_EXE@ and @CVC5_EXE@ are unset: no solver installed
-- on this machine can answer in a stub's place.
withStubSolvers :: [(String, StubReply)] -> (FilePath -> [(String, String)] -> IO ()) -> IO ()
withStubSolvers stubs body = withSystemTempDirectory "l4-prove-stubs" \dir -> do
  let stubBin = dir </> "bin"
  createDirectory stubBin
  forM_ stubs \(name, reply) -> installStub dir (stubBin </> name) name reply
  env <- envWithPath stubBin
  body dir env

-- | Put a stub at this path (with @.exe@ added on Windows), answering this.
installStub :: FilePath -> FilePath -> String -> StubReply -> IO ()
installStub dir path name reply = do
  stub <- solverStub
  copyFile stub (path <.> exeExtension)
  writeFile (dir </> name <> ".reply") (show reply)

-- | The stand-in solver built with this suite: @L4_SOLVER_STUB_BIN@, else
-- @l4-solver-stub@ on @PATH@, where @cabal test@ puts it, else what
-- @cabal list-bin@ names.
solverStub :: IO FilePath
solverStub = do
  fromEnv <- lookupEnv "L4_SOLVER_STUB_BIN"
  onPath <- maybe (findExecutable "l4-solver-stub") (pure . Just) fromEnv
  found <- case onPath of
    Just p -> pure (Just p)
    Nothing -> do
      listed <- try (readCreateProcessWithExitCode (proc "cabal" ["list-bin", "exe:l4-solver-stub"]) "")
      case listed :: Either IOException (ExitCode, String, String) of
        Right (ExitSuccess, out, _) -> do
          let p = takeWhile (`notElem` ("\r\n" :: String)) out
          ok <- doesFileExist p
          pure (if ok then Just p else Nothing)
        _ -> pure Nothing
  maybe (fail "l4-solver-stub not found: run this with cabal test, or set L4_SOLVER_STUB_BIN") pure found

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

-- | Run the action, failing the example if it takes more than the given seconds:
-- a cost that grows with the size of a value does not finish, and a test that
-- waited for it would hold up the suite instead of failing. (The child of
-- 'runL4WithEnv' is terminated when the action is interrupted.)
inSeconds :: Int -> IO a -> IO a
inSeconds seconds act = do
  r <- timeout (seconds * 1000000) act
  case r of
    Just out -> pure out
    Nothing -> do
      let msg = "l4 prove took more than " <> show seconds <> " seconds"
      expectationFailure msg
      fail msg

-- | Run the body only when a real cvc5 can be found, as @l4 prove@ finds one
-- (@CVC5_EXE@, then @cvc5@ on @PATH@). Without one it is reported PENDING,
-- never passed; with @CVC5_CHECK_REQUIRED=1@ a missing cvc5 fails the test.
withCvc5 :: IO () -> IO ()
withCvc5 act = do
  configured <- lookupEnv "CVC5_EXE"
  found <- case configured of
    Just p | not (null p) -> doesFileExist p
    _ -> maybe False (const True) <$> findExecutable "cvc5"
  required <- lookupEnv "CVC5_CHECK_REQUIRED"
  if found
    then act
    else if required == Just "1"
      then expectationFailure "CVC5_CHECK_REQUIRED=1, but no cvc5 was found (set CVC5_EXE or put cvc5 on PATH)"
      else pendingWith "skipped: cvc5 not found (set CVC5_EXE or put cvc5 on PATH); no cvc5 verdict was measured"

spec :: FilePath -> Spec
spec bin = describe "l4 prove" $ do
  it "refutes both polarities of the smallest undecidable assertion, with the witness one expects" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", assumedFixture]
    code `shouldBe` ExitFailure 2
    verdictOf 7 sout `shouldBe` "refuted"
    verdictOf 8 sout `shouldBe` "refuted"
    unwords (rowFor 7 sout) `shouldSatisfy` ("counterexample: b = FALSE" `isInfixOf`)
    unwords (rowFor 8 sout) `shouldSatisfy` ("counterexample: b = TRUE" `isInfixOf`)
    -- a counterexample is reported only once the evaluator agrees
    unwords (rowFor 7 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)
    -- `TRUE AND b` is just b
    verdictOf 9 sout `shouldBe` "refuted"
    unwords (rowFor 9 sout) `shouldSatisfy` ("counterexample: b = FALSE" `isInfixOf`)

  it "proves, refutes and leaves to the evaluator the right #ASSERTs over NUMBER" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", numbersFixture]
    code `shouldBe` ExitFailure 2
    verdictOf 12 sout `shouldBe` "proved"
    verdictOf 15 sout `shouldBe` "proved"
    verdictOf 18 sout `shouldBe` "proved"
    verdictOf 22 sout `shouldBe` "refuted"
    verdictOf 25 sout `shouldBe` "refuted"
    -- the only point at which x / x raises is 0, and the replay must raise too
    unwords (rowFor 25 sout) `shouldSatisfy` ("counterexample: x = 0" `isInfixOf`)
    unwords (rowFor 25 sout) `shouldSatisfy` ("raises" `isInfixOf`)
    -- a ground #ASSERT is the evaluator's, and is not counted as proved
    verdictOf 28 sout `shouldBe` "holds"
    sout `shouldSatisfy` ("6 #ASSERTs: 3 proved, 2 refuted, 1 decided by the evaluator" `isInfixOf`)
    sout `shouldSatisfy` ("solver: " `isInfixOf`)

  it "gives the same verdicts in its JSON report, with a count of each" $ withZ3 $ do
    (_, env) <- jsonRun (runner bin) ["prove", "--solver-first", "--json", numbersFixture]
    field "summary" env `shouldBe` Just (Object (KeyMap.fromList
      [ (Key.fromString k, Number n)
      | (k, n) <- [ ("proved", 3), ("refuted", 2), ("partial", 0), ("unknown", 0), ("defect", 0)
                  , ("holds", 1), ("fails", 0), ("error", 0), ("refused", 0) ] ]))
    [ (l, v) | a <- arrayAt "assertions" env, Just l <- [intAt "line" a], Just v <- [stringAt "verdict" a] ]
      `shouldBe` [(12, "proved"), (15, "proved"), (18, "proved"), (22, "refuted"), (25, "refuted"), (28, "holds")]

  it "proves an assertion with an ASSUME on the right of EQUALS, as one with it on the left" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", "--color", "never", assumedRightFixture]
    code `shouldBe` ExitSuccess
    map (`verdictOf` sout) [5, 6] `shouldBe` ["proved", "proved"]

  it "reports a REFUSE as the evaluator's refusal, and proves the rest in part under an ASSUME" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", "--color", "never", refuseFixture]
    code `shouldBe` ExitFailure 3
    map (`verdictOf` sout) [17, 18, 19] `shouldBe` ["refused", "holds", "partial"]
    unwords (rowFor 17 sout) `shouldSatisfy` ("this schedule is not encoded for years before 2000" `isInfixOf`)
    detailsOf 19 sout `shouldBe`
      [ "it holds wherever the rules answer rather than REFUSE"
      , "not covered: `some year` = 0, where the rules REFUSE: this schedule is not encoded for years before 2000" ]

  reportSpec bin "prove" decidedFailFixture "l4 prove"

  it "unfolds a CONSIDER over an enumeration and reads a record's fields" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", recordsFixture]
    code `shouldBe` ExitFailure 2
    verdictOf 19 sout `shouldBe` "proved"
    verdictOf 22 sout `shouldBe` "refuted"
    unwords (rowFor 22 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

  -- What no solver can work out does not stop the rest: an assertion is
  -- decided where it does not depend on it, and otherwise every such thing it
  -- depends on is named at once, with its place and what to change.
  it "names everything no solver can work out that an assertion depends on, and decides those that depend on none" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", unknownsFixture]
    code `shouldBe` ExitFailure 2
    map (`verdictOf` sout) [19, 21, 23] `shouldBe` ["unknown", "proved", "refuted"]
    let row = unwords (rowFor 19 sout)
    forM_ ["no solver can work out `SQRT` in `the side of`", "no solver can work out `LN` in `the growth of`", "13:", "17:"
          , "pass its value in as an input", "the evaluator tried"] \said ->
      row `shouldSatisfy` (said `isInfixOf`)

  -- L4 is lazy: a value a rule never reads may raise, and the rule still answers.
  it "reads only what a rule reads of a record it is given, as L4 does" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", lazyArgumentFixture]
    code `shouldBe` ExitSuccess
    verdictOf 16 sout `shouldBe` "proved"

  -- Soundness: a guard such as ISINTEGER is a hypothesis of its own
  -- obligation and never changes a NUMBER's sort, or the unguarded assertion
  -- below would be "proved" over the integers.
  it "keeps a NUMBER Real whatever guard an assertion carries" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", integersFixture]
    code `shouldBe` ExitFailure 2
    verdictOf 7 sout `shouldBe` "refuted"
    unwords (rowFor 7 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)
    map (`verdictOf` sout) [10, 16, 19, 22, 25] `shouldBe` ["proved", "proved", "refuted", "proved", "refuted"]

  it "fails with a named reason when Z3_EXE names a file that does not exist" $ do
    Output code _ serr <- runL4WithEnvExtra [("Z3_EXE", "/nonexistent/z3")] bin ["prove", "--solver-first", assumedFixture]
    code `shouldBe` ExitFailure 1
    serr `shouldSatisfy` ("Z3_EXE is set to /nonexistent/z3, which does not exist" `isInfixOf`)

  -- On Windows, a program's own search for an executable tries the current
  -- directory before PATH: a z3.exe left in a folder of rules would be run by
  -- whoever runs `l4 prove` there.
  it "looks for z3 on PATH, never in the current directory" $
    withSystemTempDirectory "l4-prove-cwd" \dir -> do
      let rules = dir </> "rules"
          noSolvers = dir </> "empty"
      createDirectory rules
      createDirectory noSolvers
      installStub dir (rules </> "z3") "z3" stubUnsat
      copyFile assumedFixture (rules </> "rules.l4")
      env <- envWithPath noSolvers
      Output code _ serr <- runL4In (Just rules) (Just env) bin ["prove", "--solver-first", "rules.l4"]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("no SMT solver found" `isInfixOf`)
      timesStarted dir "z3" `shouldReturn` 0
      -- the same z3, on PATH, is found and asked
      onPath <- envWithPath rules
      Output code' _ _ <- runL4In (Just rules) (Just onPath) bin ["prove", "--solver-first", "rules.l4"]
      code' `shouldNotBe` ExitFailure 1
      timesStarted dir "z3" `shouldReturn` 1

  -- The VS Code extension ships the pinned z3 beside l4, and links
  -- l4 onto PATH: the shipped z3 is the one asked, before any on PATH.
  it "uses the z3 beside l4 before one on PATH, also through a link to l4" $
    withSystemTempDirectory "l4-prove-beside" \dir -> do
      let shipped = dir </> "shipped"
          other = dir </> "other"
          l4 = shipped </> "bin" </> takeFileName bin
      createDirectoryIfMissing True (shipped </> "bin")
      createDirectoryIfMissing True (other </> "bin")
      copyFile bin l4
      installStub shipped (shipped </> "bin" </> "z3") "z3" stubUnsat
      installStub other (other </> "bin" </> "z3") "z3" stubUnsat
      onPath <- envWithPath (other </> "bin")
      Output code _ _ <- runL4WithEnv (Just onPath) l4 ["prove", "--solver-first", assumedFixture]
      code `shouldNotBe` ExitFailure 1
      timesStarted shipped "z3" `shouldReturn` 1
      timesStarted other "z3" `shouldReturn` 0
      -- Windows needs a privilege to make a link, which a test cannot count on
      when (os /= "mingw32") do
        let link = dir </> "link" </> "l4"
        createDirectory (dir </> "link")
        createFileLink l4 link
        Output code' _ _ <- runL4WithEnv (Just onPath) link ["prove", "--solver-first", assumedFixture]
        code' `shouldNotBe` ExitFailure 1
        timesStarted shipped "z3" `shouldReturn` 2
        timesStarted other "z3" `shouldReturn` 0

  it "writes portable SMT-LIB2 with every user name prefixed, and needs no solver to do it" $
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", numbersFixture, "--emit-smt", dir]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("no solver was run" `isInfixOf`)
      files <- listDirectory dir
      -- five obligations, and beside the one on line 15, an implication, the
      -- question whether its condition can ever be TRUE
      length files `shouldBe` 6
      doesFileExist (dir </> "numbers-15-1-premises.smt2") `shouldReturn` True
      pi' <- readFile (dir </> "numbers-22-1.smt2")
      -- `pi` is a theory symbol in some solvers; the user's must not be it
      pi' `shouldSatisfy` ("(declare-const |l4_pi| Real)" `isInfixOf`)
      pi' `shouldNotSatisfy` ("(declare-const pi " `isInfixOf`)
      pi' `shouldNotSatisfy` ("|pi|" `isInfixOf`)
      pi' `shouldSatisfy` ("(set-logic ALL)" `isInfixOf`)
      -- no solver-specific options or tactics
      pi' `shouldNotSatisfy` (":timeout" `isInfixOf`)
      pi' `shouldNotSatisfy` ("check-sat-using" `isInfixOf`)
      -- the header names the #ASSERT the script came from, so a second
      -- solver's answer maps back to file:line
      pi' `shouldSatisfy` ("; l4 prove: the negation of #ASSERT pi GREATER THAN 3, at numbers.l4:22:" `isPrefixOf`)
      twice <- readFile (dir </> "numbers-12-1.smt2")
      -- a rule is written out where it is called, under a name of its own
      twice `shouldSatisfy` ("(define-fun |l4.twice." `isInfixOf`)

  it "--emit-smt exits 1 where part of the file has an error and is left out" $
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      Output code _ _ <- runL4 bin ["prove", "--solver-first", partsFixture, "--emit-smt", dir]
      code `shouldBe` ExitFailure 1

  -- What gives no answer has to be seen where it is read, and passed over where
  -- it is not: in the choice of a rule that is passed on, in a value with a
  -- part that REFUSEs, and in the step from one length of a list to the next.
  it "judges an assertion at an input where a rule, or a part of a value, gives no answer" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", noAnswerInsideFixture]
    code `shouldBe` ExitFailure 2
    map (`verdictOf` sout) [25, 34, 53, 67] `shouldBe` ["partial", "refuted", "refuted", "refuted"]
    unwords (rowFor 25 sout) `shouldSatisfy` ("the rules REFUSE: exactly two and a half" `isInfixOf`)
    unwords (rowFor 34 sout) `shouldSatisfy` ("the assertion raises there: Division by zero" `isInfixOf`)
    forM_ [53, 67] \n -> unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agrees: the assertion is FALSE there" `isInfixOf`)

  it "finds a text that comes before, after or between those a rule puts in order" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", textsInOrderFixture]
    code `shouldBe` ExitFailure 2
    map (`verdictOf` sout) [4, 5, 6] `shouldBe` ["refuted", "refuted", "proved"]
    forM_ [4, 5] \n -> unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

  it "--all says that a rule REFUSEs where that keeps it from dividing by zero" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", "--all", refusesFirstFixture]
    code `shouldBe` ExitSuccess
    map (`verdictOf` sout) [2, 8] `shouldBe` ["proved", "proved"]
    unwords (rowFor 8 sout) `shouldSatisfy` ("members = 0: there are no members" `isInfixOf`)

  it "says that a type has no end, and does not go on for ever" $ withZ3 $ do
    Output code sout _ <- inSeconds 30 (runL4 bin ["prove", "--solver-first", typeWithoutEndFixture])
    code `shouldBe` ExitFailure 3
    unwords (rowFor 13 sout) `shouldSatisfy` ("holds itself at ever larger parameters, which has no end" `isInfixOf`)

  it "gives two #ASSERTs on one source line two scripts, named by line and column" $
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      Output code _ _ <- runL4 bin ["prove", "--solver-first", sameLineFixture, "--emit-smt", dir]
      code `shouldBe` ExitSuccess
      files <- listDirectory dir
      sort files `shouldBe` ["same-line-6-1.smt2", "same-line-6-13.smt2"]
      first <- readFile (dir </> "same-line-6-1.smt2")
      second <- readFile (dir </> "same-line-6-13.smt2")
      first `shouldSatisfy` ("(assert (not (and |l4.defined| |l4.goal|)))" `isInfixOf`)
      first `shouldSatisfy` ("(define-fun |l4.goal| () Bool |l4_b|)" `isInfixOf`)
      second `shouldSatisfy` ("(define-fun |l4.goal| () Bool (not |l4_b|))" `isInfixOf`)

  -- Two parameter names a lossy sanitiser mapped to
  -- one symbol gave duplicate binders, and z3's shadowing turned a FALSE
  -- assertion into "proved".
  it "keeps two parameters whose names differ only in `|` and `_` apart" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", collideFixture]
    code `shouldBe` ExitFailure 2
    verdictOf 12 sout `shouldBe` "refuted"
    unwords (rowFor 12 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

  -- Every zero-parameter WHERE or LET once looped (<<loop>>).
  it "lowers zero-parameter WHERE and LET locals, including one that reads another" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", localsFixture]
    code `shouldBe` ExitFailure 2
    verdictOf 14 sout `shouldBe` "proved"
    verdictOf 17 sout `shouldBe` "proved"
    verdictOf 20 sout `shouldBe` "refuted"

  -- A decided FALSE, or a decided raise, is a failing file.
  it "stops an #ASSERT the evaluator never answers, within --timeout and its memory, and goes on" $ do
    within 60 (runner bin Nothing ["prove", "--solver-first", endlessFixture, "--timeout", "1"]) \ (code, sout, _) -> do
      code `shouldBe` ExitFailure 3
      let undecided at = unwords (rowFor at sout) `shouldSatisfy` \ row ->
            "unknown" `isInfixOf` row && not ("loop" `isInfixOf` row)
              && ("the evaluator gave no answer" `isInfixOf` row || "the evaluator stopped at a limit" `isInfixOf` row)
      undecided 9
      undecided 10
      unwords (rowFor 11 sout) `shouldSatisfy` ("holds" `isInfixOf`)
    -- with time enough on any machine, its memory runs out first
    within 120 (runner bin Nothing ["prove", "--solver-first", endlessFixture, "--timeout", "60"]) \ (code, sout, _) -> do
      code `shouldBe` ExitFailure 3
      unwords (rowFor 9 sout) `shouldSatisfy` ("it used more than 2048 MB of memory" `isInfixOf`)

  it "evaluates no directive of a file it imports, and neither do the other analyses" $ withZ3 $
    forM_ ["prove", "coverage", "verify", "lts"] \ verb ->
      within 60 (runner bin Nothing [verb, endlessImportFixture]) \ (code, _, _) -> code `shouldBe` ExitSuccess

  it "exits 2 when the evaluator decides an #ASSERT FALSE or it raises" $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", decidedFailFixture]
    code `shouldBe` ExitFailure 2
    verdictOf 3 sout `shouldBe` "fails"
    verdictOf 4 sout `shouldBe` "error"

  -- A counterexample prints exactly, so it reproduces under l4 run.
  it "prints a counterexample that is not a whole number exactly" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", exactFixture]
    code `shouldBe` ExitFailure 2
    unwords (rowFor 6 sout) `shouldSatisfy` ("counterexample: x = 4 DIVIDED BY 3" `isInfixOf`)

  -- An unwritable --emit-smt directory is
  -- a one-line refusal, not a raw exception.
  it "refuses an --emit-smt directory it cannot create in one line, exit 1" $
    withSystemTempDirectory "l4-prove-emit" \tmp -> do
      -- a directory inside a file cannot be made, on any platform
      let file = tmp </> "a-file"
          target = file </> "x"
      writeFile file ""
      Output code _ serr <- runL4 bin ["prove", "--solver-first", numbersFixture, "--emit-smt", target]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` (("l4 prove: cannot write the scripts to " <> target) `isInfixOf`)
      serr `shouldNotSatisfy` ("CallStack" `isInfixOf`)
      length (lines serr) `shouldBe` 1
      listDirectory tmp `shouldReturn` ["a-file"]

  -- The names given to what a rule works out must not meet a name the author
  -- wrote: they start `l4.`, and '#' is escaped inside an author's.
  it "keeps the names of what a rule works out apart from an ASSUME spelled `inner#2`" $
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      Output code _ _ <- runL4 bin ["prove", "--solver-first", hashNameFixture, "--emit-smt", dir]
      code `shouldBe` ExitSuccess
      script <- readFile (dir </> "hash-name-17-1.smt2")
      script `shouldSatisfy` ("(declare-const |l4_x| Real)" `isInfixOf`)
      script `shouldSatisfy` ("(declare-const |l4_inner_h2| Real)" `isInfixOf`)
      script `shouldSatisfy` ("(define-fun |l4.inner." `isInfixOf`)
      script `shouldNotSatisfy` ("|l4_inner#2|" `isInfixOf`)

  -- cvc5 1.1.2 refuses a quoted symbol as the index of `_ is` (measured
  -- 2026-12-03), and SMT-LIB makes `|c|` and `c` one symbol when `c` is
  -- simple, so a tester's constructor is written bare; its declaration keeps
  -- the bars. A tester comes from a pattern (`CONSIDER`, as here) or from a
  -- field read on a type with several constructors (the next test).
  it "writes a constructor's tester with the constructor bare, the spelling cvc5 1.1.2 needs" $
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      Output code _ _ <- runL4 bin ["prove", "--solver-first", recordsFixture, "--emit-smt", dir]
      code `shouldBe` ExitSuccess
      script <- readFile (dir </> "records-19-1.smt2")
      script `shouldSatisfy` ("((_ is l4C_red) (|l4F_Item#colour| |l4_i|))" `isInfixOf`)
      script `shouldNotSatisfy` ("(_ is |" `isInfixOf`)
      script `shouldSatisfy` ("((|l4C_red|) (|l4C_green|) (|l4C_blue|))" `isInfixOf`)

  it "writes the tester of a field read on a type with several constructors bare too" $
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      Output code _ _ <- runL4 bin ["prove", "--solver-first", fieldReadFixture, "--emit-smt", dir]
      code `shouldBe` ExitSuccess
      script <- readFile (dir </> "field-read-12-1.smt2")
      script `shouldSatisfy` ("(_ is l4C_circle)" `isInfixOf`)
      script `shouldNotSatisfy` ("(_ is |" `isInfixOf`)

  -- A choice name with a space, and a second `red`, would need bars as they
  -- stand; they are spelled in simple-symbol characters instead.
  it "spells a spaced choice name and a shared one so that their testers are bare too" $
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      Output code _ _ <- runL4 bin ["prove", "--solver-first", ctorNamesFixture, "--emit-smt", dir]
      code `shouldBe` ExitSuccess
      script <- readFile (dir </> "ctor-names-34-1.smt2")
      script `shouldSatisfy` ("(_ is l4C_pale_u20_blue)" `isInfixOf`)
      script `shouldSatisfy` ("(_ is l4C_red)" `isInfixOf`)
      script `shouldSatisfy` ("(_ is l4C_red_2)" `isInfixOf`)
      script `shouldNotSatisfy` ("(_ is |" `isInfixOf`)

  it "proves and refutes over those names, reading a spelled constructor back from the model" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", ctorNamesFixture]
    code `shouldBe` ExitFailure 2
    verdictOf 34 sout `shouldBe` "proved"
    verdictOf 38 sout `shouldBe` "refuted"
    unwords (rowFor 38 sout) `shouldSatisfy` ("counterexample: y = red, x = `pale blue`" `isInfixOf`)
    unwords (rowFor 38 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

  it "refutes an assertion over the three, the evaluator agreeing" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", hashNameFixture]
    code `shouldBe` ExitFailure 2
    verdictOf 17 sout `shouldBe` "refuted"
    unwords (rowFor 17 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

  -- A projection out of a constructor needs only its
  -- own field defined, as L4 evaluates only the fields it reads.
  it "proves an assertion that reads one field of a record whose other field would raise" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", lazyFieldFixture]
    code `shouldBe` ExitSuccess
    verdictOf 16 sout `shouldBe` "proved"

  -- What the evaluator does with an ASSUME, which is not always to stop, and
  -- what this command makes of it.
  describe "an #ASSERT that reads an ASSUME" $ do
    it "is proved or refuted when it reaches the ASSUME only through a rule, and the evaluator's own answers are not proved again" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", throughRuleFixture]
      code `shouldBe` ExitFailure 2
      verdictOf 11 sout `shouldBe` "proved"
      verdictOf 14 sout `shouldBe` "refuted"
      -- a negative price: which one is the solver's choice (z3 4.16 says -1, an
      -- older z3 may say another), and the assertion is false at every one
      unwords (rowFor 14 sout) `shouldSatisfy` ("counterexample: `the price` = -" `isInfixOf`)
      unwords (rowFor 14 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)
      -- this one reads no ASSUME: the evaluator decides it, and it is not an obligation
      verdictOf 17 sout `shouldBe` "holds"
      sout `shouldSatisfy` ("3 #ASSERTs: 1 proved, 1 refuted, 1 decided by the evaluator" `isInfixOf`)

    -- `l4 run` calls the first of these FALSE and the second TRUE, and both are
    -- wrong: handed an assumed choice, the evaluator takes the OTHERWISE arm of
    -- a CONSIDER, as if the ASSUME were a choice that matched no WHEN.
    -- The first is TRUE whichever choice c is, and the second is not.
    it "is sent to the solver even where the evaluator has an answer, because the evaluator's answer can be wrong" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", ctorNamesFixture]
      code `shouldBe` ExitFailure 2
      verdictOf 34 sout `shouldBe` "proved"
      verdictOf 38 sout `shouldBe` "refuted"
      sout `shouldSatisfy` ("2 #ASSERTs: 1 proved, 1 refuted\n" `isInfixOf`)

    it "is replayed at its model with the ASSUME bound where the ASSUME is under a nested section" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", nestedSectionFixture]
      code `shouldBe` ExitFailure 2
      verdictOf 8 sout `shouldBe` "refuted"
      unwords (rowFor 8 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

    -- The example of doc/tutorials/getting-started/proving-assertions.md: the
    -- fixture is refund-example.l4 with the page's two assertions added after a
    -- blank line each, so the positions below are the ones the page prints.
    it "is refuted at a negative price and proved for a price that is not negative, as the tutorial says" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", refundFixture]
      code `shouldBe` ExitFailure 2
      verdictOf 10 sout `shouldBe` "refuted"
      -- a negative price, whichever one the solver chooses; the evaluator must agree
      unwords (rowFor 10 sout) `shouldSatisfy` ("counterexample: `the price paid` = -" `isInfixOf`)
      unwords (rowFor 10 sout) `shouldSatisfy` ("the evaluator agrees: the assertion is FALSE there" `isInfixOf`)
      verdictOf 12 sout `shouldBe` "proved"

    it "is given values when the ASSUME is declared in an imported file, too" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", importedAssumeFixture]
      code `shouldBe` ExitFailure 2
      map (`verdictOf` sout) [5, 6] `shouldBe` ["refuted", "proved"]
      unwords (rowFor 5 sout) `shouldSatisfy` ("counterexample: `the cap` = -" `isInfixOf`)
      unwords (rowFor 5 sout) `shouldSatisfy` ("the evaluator agrees: the assertion is FALSE there" `isInfixOf`)

  -- A file with nothing to prove, or that cannot be checked.
  it "has nothing to prove in a file with no #ASSERT, and exits 0 without a solver" $ do
    Output code sout _ <- runL4WithEnvExtra [("PATH", ""), ("Z3_EXE", "")] bin ["prove", "--solver-first", cleanFixture]
    code `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("no #ASSERT in this file" `isInfixOf`)

  it "exits 1 for a file that does not type-check" $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", typecheckErrorFixture]
    code `shouldBe` ExitFailure 1
    sout `shouldNotSatisfy` ("coverage:" `isInfixOf`)

  -- A field's selector is a symbol of its own, one for each definition of a
  -- field, whatever its name; two of one name were once one symbol, and the
  -- run was reported as a DEFECT before any solver saw it.
  describe "the names of fields in the script" $ do
    it "gives two constructors of one type that share a field name a selector each" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", dupFieldFixture]
      code `shouldBe` ExitSuccess
      verdictOf 10 sout `shouldBe` "proved"

    it "gives two imported types of one name, each with a field of one name, a selector each" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", sameFieldFixture]
      code `shouldBe` ExitFailure 2
      verdictOf 10 sout `shouldBe` "refuted"
      unwords (rowFor 10 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)
      verdictOf 13 sout `shouldBe` "proved"

  -- Where the encoding is stricter than the evaluator, a counterexample the
  -- evaluator does not share is reported as a DEFECT, though nothing
  -- is wrong with the rule: these run the cases that were.
  describe "what the evaluator looks at" $ do
    it "does not evaluate the subject of a CONSIDER that only a variable or OTHERWISE binds, or a field no pattern or body reads" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", lazySubjectFixture]
      code `shouldBe` ExitFailure 2
      map (`verdictOf` sout) [12, 14, 16] `shouldBe` ["proved", "proved", "proved"]
      map (`verdictOf` sout) [18, 20] `shouldBe` ["refuted", "refuted"]
      sout `shouldNotSatisfy` ("DEFECT" `isInfixOf`)

    it "matches the parts of a constructor pattern in turn, and does not evaluate one after the first that fails to match" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", lazySubpatternFixture]
      code `shouldBe` ExitFailure 2
      verdictOf 13 sout `shouldBe` "proved"
      verdictOf 17 sout `shouldBe` "refuted"
      unwords (rowFor 17 sout) `shouldSatisfy` ("the evaluator agrees: the assertion raises there" `isInfixOf`)
      sout `shouldNotSatisfy` ("DEFECT" `isInfixOf`)

    it "stops comparing two records at the first field that differs, and does not look at the fields of two constructors" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", lazyEqualsFixture]
      code `shouldBe` ExitFailure 2
      map (`verdictOf` sout) [16, 20] `shouldBe` ["proved", "proved"]
      map (`verdictOf` sout) [18, 22] `shouldBe` ["refuted", "refuted"]
      sout `shouldNotSatisfy` ("DEFECT" `isInfixOf`)

  -- The script asks the solver for the two parts of the negated assertion
  -- (`l4.defined` and `l4.goal`), and what the evaluator finds at the model
  -- has to be what they say. Stub solvers give models that disagree: a real
  -- solver does so only when the encoding is wrong.
  describe "the solver's own reading of its model" $ do
    let sat defined goal x = Says ("sat\n((l4_x " <> x <> ") (l4.defined " <> defined <> ") (l4.goal " <> goal <> "))") 0

    -- The solver reaches the failure as a raise and L4 as FALSE: the encoding was
    -- stricter than L4, which cannot hide a failure. A counterexample.
    it "reports as refuted a counterexample where the solver says the assertion raises and the evaluator says it is FALSE" $
      withStubSolvers [("z3", sat "false" "false" "(- 1.0)")] \_ env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", "--solver-first", secondFailsFixture]
        code `shouldBe` ExitFailure 2
        verdictOf 6 sout `shouldBe` "refuted"
        unwords (rowFor 6 sout) `shouldSatisfy` ("the evaluator agrees: the assertion is FALSE there" `isInfixOf`)

    it "reports a counterexample where the solver says the assertion is FALSE and the evaluator says it raises" $
      withStubSolvers [("z3", sat "true" "false" "0.0")] \_ env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", "--solver-first", raisesFixture]
        code `shouldBe` ExitFailure 4
        verdictOf 6 sout `shouldBe` "DEFECT"
        unwords (rowFor 6 sout) `shouldSatisfy` ("the solver says the assertion is FALSE at x = 0, but the evaluator says it raises there" `isInfixOf`)

    it "reports a counterexample where the solver's values say the assertion holds and the evaluator says it is FALSE" $
      withStubSolvers [("z3", sat "true" "true" "(- 1.0)")] \_ env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", "--solver-first", secondFailsFixture]
        code `shouldBe` ExitFailure 4
        unwords (rowFor 6 sout) `shouldSatisfy` ("the solver says the assertion holds at x = -1, but the evaluator says it is FALSE there" `isInfixOf`)

    it "still reports a counterexample where the two agree, whether FALSE or a raise" $ do
      withStubSolvers [("z3", sat "true" "false" "(- 1.0)")] \_ env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", "--solver-first", secondFailsFixture]
        code `shouldBe` ExitFailure 2
        unwords (rowFor 6 sout) `shouldSatisfy` ("the evaluator agrees: the assertion is FALSE there" `isInfixOf`)
      withStubSolvers [("z3", sat "false" "false" "0.0")] \_ env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", "--solver-first", raisesFixture]
        code `shouldBe` ExitFailure 2
        unwords (rowFor 6 sout) `shouldSatisfy` ("the evaluator agrees: the assertion raises there" `isInfixOf`)

  describe "--help" $ do
    -- the help library re-flows an ordinary footer into one paragraph, which
    -- ran the headings and the lists of the text into running prose
    it "keeps the line breaks of the text on what a verdict means" $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", "--help"]
      code `shouldBe` ExitSuccess
      let ls = lines sout
      ls `shouldContain` ["WHAT A VERDICT MEANS"]
      ls `shouldContain` ["  Every #ASSERT that reads an ASSUME goes to the solver: it says something"]
      ls `shouldContain` ["EXIT STATUS"]

    it "gives exit status 0 as the page does: nothing refuted, unknown or in defect" $ do
      Output _ help _ <- runL4 bin ["prove", "--solver-first", "--help"]
      help `shouldSatisfy` ("0  nothing refuted, unknown or in defect" `isInfixOf`)
      help `shouldNotSatisfy` ("0 every obligation proved" `isInfixOf`)

    -- An #ASSERT the evaluator decides is TRUE (exit 0), FALSE (2), raises (2) or
    -- is a REFUSE (0), as measured; the text of status 0 says all of that, and
    -- the status of a REFUSE is not changed by saying so.
    it "says that a REFUSE the evaluator decided keeps exit status 0, and it does" $ do
      Output _ help _ <- runL4 bin ["prove", "--solver-first", "--help"]
      help `shouldSatisfy` ("came out TRUE or was a" `isInfixOf`)
      help `shouldSatisfy` ("REFUSE, the rule's own answer, on which l4 run also exits 0" `isInfixOf`)
      Output code sout _ <- runL4 bin ["prove", "--solver-first", refuseExitFixture]
      code `shouldBe` ExitSuccess
      verdictOf 8 sout `shouldBe` "refused"
      unwords (rowFor 8 sout) `shouldSatisfy` ("this case is not modelled" `isInfixOf`)

    -- A solver that crashes or runs out of memory has given no answer, and
    -- cvc5 is asked next, as after a timeout; the help said only "unknown".
    it "says that a solver that crashes or runs out of memory leaves the assertion to cvc5, which gets the very question" $ do
      Output _ help _ <- runL4 bin ["prove", "--solver-first", "--help"]
      let ls = lines help
      ls `shouldContain` ["  Where it gives no answer (a timeout, a crash, running out of memory,"]
      ls `shouldContain` ["  or its own unknown), cvc5 (CVC5_EXE, else cvc5 on PATH) is asked the"]
      ls `shouldContain` ["  z3 (Z3_EXE, else the z3 shipped beside l4, else z3 on PATH) is asked"]
      ls `shouldContain` ["  first, with 2048 MB of memory. Z3_MEMORY_MB, if set, gives it another"]
      ls `shouldContain` ["  limit, in MB."]

    it "says what it does not attempt" $ do
      Output _ help _ <- runL4 bin ["prove", "--solver-first", "--help"]
      unwords (words help) `shouldSatisfy` ("Not attempted: the #ASSERTs of imported files, and #ASSERT REFUSED." `isInfixOf`)

  -- The operators the lowering encodes by hand. Each line is proved or refuted,
  -- and the evaluator, which does the sum itself, must agree: a wrong encoding
  -- of one gives a DEFECT or the wrong verdict here (measured with
  -- ROUND at a half sent to the upper whole number: three lines fail).
  describe "the arithmetic operators" $ do
    it "encodes MODULO, CEILING, FLOOR, a percentage and ROUND (to the even whole number at a half) as the evaluator computes them" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", operatorsFixture]
      code `shouldBe` ExitFailure 2
      sout `shouldNotSatisfy` ("DEFECT" `isInfixOf`)
      map (`verdictOf` sout) [10, 14, 18, 19, 20, 21, 26, 27, 29, 31, 33] `shouldBe` replicate 11 "proved"
      map (`verdictOf` sout) [12, 16, 23, 24, 34] `shouldBe` replicate 5 "refuted"
      -- a MODULO of a number that is not whole, or by zero, raises; the others are FALSE
      forM_ [12, 16] \n -> unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agrees: the assertion raises there" `isInfixOf`)
      forM_ [23, 24, 34] \n -> unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agrees: the assertion is FALSE there" `isInfixOf`)
      sout `shouldSatisfy` ("16 #ASSERTs: 11 proved, 5 refuted\n" `isInfixOf`)

  -- A local definition and the argument of a ROUND are each bound once in the
  -- solver's question, so a chain of them does not multiply it; a limit stays as
  -- a backstop, and is met where the question is large for another reason.
  describe "the size of the question" $ do
    it "proves a chain of twenty-two local definitions that each double the one before, and a short one" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", localsChainFixture]
      code `shouldBe` ExitSuccess
      verdictOf 48 sout `shouldBe` "proved"
      verdictOf 49 sout `shouldBe` "proved"

    it "proves ROUNDs inside ROUNDs, and local definitions that are each a ROUND of the one before, twelve deep" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", roundsFixture]
      code `shouldBe` ExitFailure 2
      map (`verdictOf` sout) [28, 29] `shouldBe` ["proved", "proved"]
      verdictOf 31 sout `shouldBe` "refuted"
      unwords (rowFor 31 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

    it "proves a banded rule of twenty-four local definitions, each used three times, and refutes its unguarded form" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", bandsFixture]
      code `shouldBe` ExitFailure 2
      verdictOf 36 sout `shouldBe` "proved"
      verdictOf 38 sout `shouldBe` "refuted"
      unwords (rowFor 38 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

    -- what a local can raise is charged where it is used, not where it is bound
    it "charges what a shared local can raise where it is used" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", localsSharedFixture]
      code `shouldBe` ExitFailure 2
      map (`verdictOf` sout) [42, 45, 49, 53] `shouldBe` replicate 4 "proved"
      map (`verdictOf` sout) [47, 51] `shouldBe` ["refuted", "refuted"]
      forM_ [47, 51] \n -> unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agrees: the assertion raises there" `isInfixOf`)
      sout `shouldNotSatisfy` ("DEFECT" `isInfixOf`)

    -- a shared local first used in a nested LET, in a CONSIDER arm, in a compared
    -- record, in a rule called twice, as a CONSIDER subject, and in both arms of
    -- an IF: all nine rows, each the verdict its comment in the file says
    it "gives the right verdict for a shared local first used in each tricky scope, on all nine assertions" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", localsTrickyFixture]
      code `shouldBe` ExitFailure 2
      map (`verdictOf` sout) [29, 31, 35, 37, 39, 41, 43, 45, 47]
        `shouldBe` ["proved", "proved", "refuted", "proved", "proved", "refuted", "refuted", "proved", "proved"]
      forM_ [35, 41, 43] \n -> unwords (rowFor n sout) `shouldSatisfy` ("counterexample: x = 0" `isInfixOf`)
      json <- proveJson bin Nothing localsTrickyFixture
      forM_ [29, 31, 37, 39, 45, 47] \n -> pointsAt n json `shouldSatisfy` maybe False (> 0)
      sout `shouldNotSatisfy` ("DEFECT" `isInfixOf`)

    -- EQUALS on records walks the fields only where they are known, which is the
    -- first constructor and no further: records seventeen levels deep that a rule
    -- returns are compared in one step, and the proof is checked at a few points.
    it "proves a comparison of two records seventeen deep that a rule returns, and checks it" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", deepEqualsFixture]
      code `shouldBe` ExitSuccess
      verdictOf 82 sout `shouldBe` "proved"
      sout `shouldNotSatisfy` ("too large to send to a solver" `isInfixOf`)
      json <- proveJson bin Nothing deepEqualsFixture
      pointsAt 82 json `shouldBe` Just 3

    -- Two records twenty deep are small to write down, and too large to check a
    -- proof against: both rows say so, in plain words. (The backstop on the
    -- question's size is tested above, with CONSIDERs.)
    it "stops two records nested twenty deep, whether or not they come out of a rule, for the size of their values, in plain words" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", wideEqualsFixture]
      code `shouldBe` ExitFailure 3
      forM_ [75, 76] \n -> do
        verdictOf n sout `shouldBe` "unknown"
        unwords (rowFor n sout) `shouldSatisfy` ("the evaluator could check the proof at no point" `isInfixOf`)
        unwords (rowFor n sout) `shouldNotSatisfy` (\t -> any (`isInfixOf` t) ["steps", "symbols and numbers", "too large to send"])
        forM_ ["`x`", "`y`"] \input ->
          unwords (rowFor n sout) `shouldSatisfy` (("the smallest value of the type of " <> input <> " is too large for the evaluator") `isInfixOf`)

  -- L4 never evaluates a local that nothing uses, whatever is in it: a square
  -- root, a circle, a REFUSE, a FETCH, the clock. So it is no reason not to
  -- prove what the rule answers.
  describe "a local that nothing uses" $ do
    it "does not stop a proof, whatever it holds" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", unusedLocalsFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("12 #ASSERTs: 12 proved\n" `isInfixOf`)

    it "is a counterexample where it is used and refers to itself in a circle" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", circularLocalsFixture]
      code `shouldBe` ExitFailure 2
      map (`verdictOf` sout) [13, 24] `shouldBe` ["proved", "refuted"]
      unwords (rowFor 24 sout) `shouldSatisfy` ("the evaluator agrees: the assertion raises there: Infinite loop detected" `isInfixOf`)

  -- A solver that says "unsat" to everything stands for a wrong encoding that
  -- proves too much, and a z3 that is right cannot show what the evaluator's
  -- check of a proof misses: so each of these asserts something that is false
  -- at a point only a careful enough check tries, and the check must find it.
  describe "the evaluator's check of a proof, against a solver that says unsat to everything" $ do
    let againstUnsat fixture body = withStubSolvers [("z3", stubUnsat)] \_ env -> do
          out <- runL4WithEnv (Just env) bin ["prove", "--solver-first", fixture]
          body out

    it "tries a number the rule mentions, however many it mentions" $
      againstUnsat sampleLiteralsFixture \(Output code sout _) -> do
        code `shouldBe` ExitFailure 4
        verdictOf 7 sout `shouldBe` "DEFECT"
        unwords (rowFor 7 sout) `shouldSatisfy` ("at x = 5000 the evaluator says it is FALSE" `isInfixOf`)

    it "tries a date in 1900, one in year 0 and one before it" $
      againstUnsat sampleDatesFixture \(Output code sout _) -> do
        code `shouldBe` ExitFailure 4
        map (`verdictOf` sout) [13, 14, 15] `shouldBe` ["DEFECT", "DEFECT", "DEFECT"]
        unwords (rowFor 13 sout) `shouldSatisfy` ("1900" `isInfixOf`)

    it "does not give two inputs the same value at every point" $
      againstUnsat sampleDiagonalFixture \(Output code sout _) -> do
        code `shouldBe` ExitFailure 4
        verdictOf 7 sout `shouldBe` "DEFECT"
        unwords (rowFor 7 sout) `shouldSatisfy` ("the evaluator says it is FALSE" `isInfixOf`)

    it "tries a number held three records deep at more than one value" $
      againstUnsat sampleDeepFixture \(Output code sout _) -> do
        code `shouldBe` ExitFailure 4
        map (`verdictOf` sout) [9, 10] `shouldBe` ["DEFECT", "DEFECT"]

    it "says which constructors no sample value could use, when every value built with one is too large" $
      againstUnsat sampleBigArmFixture \(Output code sout _) -> do
        code `shouldBe` ExitSuccess
        map (`verdictOf` sout) [74, 76] `shouldBe` ["proved", "proved"]
        forM_ [74, 76] \n ->
          unwords (rowFor n sout) `shouldSatisfy` ("the check tried no value built with `Big`: each is too large" `isInfixOf`)

  -- The points themselves: against a solver that says "unsat" to everything,
  -- each assertion below is false at points that a scheme which lost one of
  -- them would never try, and the check must find it.
  describe "the points of the evaluator's check of a proof, against a solver that says unsat to everything" $ do
    let againstUnsat fixture body = withStubSolvers [("z3", stubUnsat)] \_ env -> do
          out <- runL4WithEnv (Just env) bin ["prove", "--solver-first", fixture]
          body out
        againstUnsatJson fixture body = withStubSolvers [("z3", stubUnsat)] \_ env ->
          proveJson bin (Just env) fixture >>= body
        -- the values in "... but at x = 1, y = 2 the evaluator says ..."
        valuesAt n sout =
          let row = unwords (rowFor n sout)
              afterAt = drop 7 (snd (breakOn "but at " row))
              bindings = fst (breakOn " the evaluator" afterAt)
          in [ dropWhile (== ' ') (drop 1 (dropWhile (/= '=') b)) | b <- splitOnComma bindings ]
        breakOn pat str = go "" str
          where go acc rest | pat `isPrefixOf` rest = (reverse acc, rest)
                            | otherwise = case rest of [] -> (reverse acc, []); (c : cs) -> go (c : acc) cs
        splitOnComma str = case break (== ',') str of
          (a', []) -> [a']
          (a', _ : rest) -> a' : splitOnComma rest

    -- two inputs are given the same value at some points, and different values at others
    it "tries two inputs at equal values, however many numbers the rule writes, and counts 64 points of three inputs" $
      againstUnsat sampleEqualInputsFixture \(Output code sout _) -> do
        code `shouldBe` ExitFailure 4
        forM_ [13, 15, 17] \n -> do
          verdictOf n sout `shouldBe` "DEFECT"
          let vs = valuesAt n sout
          length vs `shouldSatisfy` (>= 2)
          vs `shouldSatisfy` (\xs -> case xs of { (v : rest) -> all (== v) rest; [] -> False })
        verdictOf 19 sout `shouldBe` "proved"
        -- two inputs of nine values each: 81 combinations, and 64 of them asked
        verdictOf 23 sout `shouldBe` "proved"
      >> againstUnsatJson sampleEqualInputsFixture \json ->
        map (`pointsAt` json) [19, 23] `shouldBe` [Just 64, Just 64]

    -- every input takes the smallest number the rule writes, not the first input alone
    it "gives the second input the smallest number the rule writes, with ten numbers written" $
      againstUnsat sampleFirstLiteralFixture \(Output code sout _) -> do
        code `shouldBe` ExitFailure 4
        verdictOf 9 sout `shouldBe` "DEFECT"
        unwords (rowFor 9 sout) `shouldSatisfy` ("y = 1001" `isInfixOf`)

    -- zero and a half are kept, and so are numbers across the whole range
    it "keeps a half, and the largest of the numbers a rule writes, when it writes sixty-six" $
      againstUnsat sampleManyLiteralsFixture \(Output code sout _) -> do
        code `shouldBe` ExitFailure 4
        verdictOf 10 sout `shouldBe` "DEFECT"
        unwords (rowFor 10 sout) `shouldSatisfy` ("at x = 0.5 the evaluator says it is FALSE" `isInfixOf`)
        verdictOf 11 sout `shouldBe` "DEFECT"
        unwords (rowFor 11 sout) `shouldSatisfy` ("at x = 65001 the evaluator says it is FALSE" `isInfixOf`)

    -- the options of a choice take turns
    it "tries the second option of a choice before the first has a second value" $
      againstUnsat sampleOptionsFixture \(Output code sout _) -> do
        code `shouldBe` ExitFailure 4
        verdictOf 15 sout `shouldBe` "DEFECT"
        unwords (rowFor 15 sout) `shouldSatisfy` ("p = Beta OF" `isInfixOf`)

    -- the budget never costs a choice an option that is cheap to try, and says when it
    -- stopped the check
    it "tries the second option of a choice whose first holds a huge record, and says the check stopped" $
      againstUnsat sampleBudgetArmFixture \(Output code sout _) -> do
        code `shouldBe` ExitFailure 4
        verdictOf 81 sout `shouldBe` "DEFECT"
        unwords (rowFor 81 sout) `shouldSatisfy` ("b = Other OF" `isInfixOf`)
        verdictOf 82 sout `shouldBe` "proved"
        unwords (rowFor 82 sout) `shouldSatisfy` ("the check stopped adding points at a million parts" `isInfixOf`)

  -- The levels together, in the binary: each assertion is false at one point
  -- that only a combination that holds at every level reaches (two fields of one
  -- record, a choice beside a number, a number past the first ones written), so
  -- the stub that says unsat must be caught by the check at each.
  describe "the check of a proof, at the levels together, against a solver that says unsat to everything" $ do
    let againstUnsat fixture body = withStubSolvers [("z3", stubUnsat)] \_ env -> do
          out <- runL4WithEnv (Just env) bin ["prove", "--solver-first", fixture]
          body out
        againstUnsatJson fixture body = withStubSolvers [("z3", stubUnsat)] \_ env ->
          proveJson bin (Just env) fixture >>= body
        defectAt n sout = do
          verdictOf n sout `shouldBe` "DEFECT"
          unwords (rowFor n sout) `shouldSatisfy` ("the evaluator says it is FALSE" `isInfixOf`)

    it "finds the largest number of thirty written with two inputs, one in the upper half, and one of forty held by a choice" $
      againstUnsat sampleUpperLiteralFixture \(Output code sout _) -> do
        code `shouldBe` ExitFailure 4
        forM_ [23, 24, 25] \n -> defectAt n sout
        unwords (rowFor 23 sout) `shouldSatisfy` ("x = 30001" `isInfixOf`)
        unwords (rowFor 24 sout) `shouldSatisfy` ("y = 25001" `isInfixOf`)
        unwords (rowFor 25 sout) `shouldSatisfy` ("p = Alpha OF 35001" `isInfixOf`)

    it "finds what is false only where two fields of one record meet: two choices, a choice and a number, two equal numbers" $
      againstUnsat sampleRecordsFixture \(Output code sout _) -> do
        code `shouldBe` ExitFailure 4
        forM_ [36, 37, 38, 39, 40] \n -> defectAt n sout

    it "finds what is false only where two choices of one record are both Alpha, with no number written" $
      againstUnsat sampleRecordsBareFixture \(Output code sout _) -> do
        code `shouldBe` ExitFailure 4
        defectAt 14 sout

    it "names the options no point used when the budget stopped the check, and does not try each of twelve huge options" $
      againstUnsat sampleCtorsFixture \(Output code sout _) -> do
        code `shouldBe` ExitSuccess
        verdictOf 90 sout `shouldBe` "proved"
        let row = unwords (rowFor 90 sout)
        row `shouldSatisfy` ("no point used `X7`, `X8`, `X9`, `X10`, `X11`, `X12`" `isInfixOf`)
      >> againstUnsatJson sampleCtorsFixture \json -> pointsAt 90 json `shouldBe` Just 6

  -- ... and a check at many points of a huge record would take as long as
  -- they add up to, so it stops adding points once the parts it has handed to
  -- the evaluator come to a million (at least one point is always asked).
  -- ... and what that costs does not grow with the parts of a value: one step
  -- for each level of a record, not for each part. A version that made the value
  -- of each field once for every occurrence of it took twice as long at every
  -- level, and a record twenty-eight levels deep ran for minutes.
  describe "the cost of the evaluator's check of a proof" $ do
    it "finds that a record twenty-eight levels deep is too large to check against in seconds, not in minutes" $
      withStubSolvers [("z3", stubUnsat)] \_ env -> do
        Output code sout _ <- inSeconds 20 (runL4WithEnv (Just env) bin ["prove", "--solver-first", deepRecordsCostFixture])
        code `shouldBe` ExitFailure 3
        verdictOf 122 sout `shouldBe` "unknown"
        unwords (rowFor 122 sout) `shouldSatisfy` ("the smallest value of the type of `x` is too large for the evaluator" `isInfixOf`)

    -- a record that holds the two before it, so that a value of the last has
    -- more parts than anything could hold, and every record above the size
    -- has a first field with no value that small
    it "finds that a record built from the two before it, thirty-six levels up, is too large to check against in seconds" $
      withStubSolvers [("z3", stubUnsat)] \_ env -> do
        Output code sout _ <- inSeconds 20 (runL4WithEnv (Just env) bin ["prove", "--solver-first", deepDagCostFixture])
        code `shouldBe` ExitFailure 3
        verdictOf 160 sout `shouldBe` "unknown"
        unwords (rowFor 160 sout) `shouldSatisfy` ("the smallest value of the type of `r` is too large for the evaluator" `isInfixOf`)

    -- the values of the inner choice are the same for every option of the outer
    it "proves a choice of a hundred and twelve options that each hold a choice of as many, in seconds" $
      withStubSolvers [("z3", stubUnsat)] \_ env -> do
        Output code sout _ <- inSeconds 10 (runL4WithEnv (Just env) bin ["prove", "--solver-first", choiceOfChoicesCostFixture])
        code `shouldBe` ExitSuccess
        verdictOf 239 sout `shouldBe` "proved"
        json <- proveJson bin (Just env) choiceOfChoicesCostFixture
        pointsAt 239 json `shouldBe` Just 64

  describe "the size of the evaluator's check of a proof" $ do
    it "asks at a few points, and not sixty-four, of two records of about a hundred thousand parts each" $
      withStubSolvers [("z3", stubUnsat)] \_ env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", "--solver-first", sampleWideFixture]
        code `shouldBe` ExitSuccess
        verdictOf 56 sout `shouldBe` "proved"
        json <- proveJson bin (Just env) sampleWideFixture
        pointsAt 56 json `shouldBe` Just 6

  -- Each value a rule works out is written once, so CONSIDERs nested as each
  -- other's subjects are a short question. One that cannot be short is not
  -- written to its end: what is left of it may be anything.
  describe "dates" $ do
    it "are proved about for every date, whatever its year, and TODAY and the time of day too" $ withZ3 $ do
      Output code sout _ <- inSeconds 60 (runL4 bin ["prove", datesFixture])
      code `shouldBe` ExitFailure 2
      [ (n, v) | n <- [15 .. 23] <> [27], let v = verdictOf n sout, v /= "proved" ] `shouldBe` []
      [ (n, v) | n <- [31 .. 35], let v = verdictOf n sout, v /= "refuted" ] `shouldBe` []

    it "are proved about for one day as TODAY where that is given" $ withZ3 $ do
      Output _ sout _ <- inSeconds 60 (runL4 bin ["prove", datesFixture, "--fixed-now", "2025-12-31T17:00:00Z"])
      verdictOf 22 sout `shouldBe` "proved"
      -- it is no input then: only the other date is one
      unwords (rowFor 33 sout) `shouldSatisfy` ("counterexample: `one date` = " `isInfixOf`)
      unwords (rowFor 33 sout) `shouldNotSatisfy` ("TODAY = " `isInfixOf`)

    it "are said to matter where a missing day is counted another way" $ withZ3 $ do
      Output _ sout _ <- inSeconds 60 (runL4 bin ["prove", datesFixture])
      [ n | n <- [15 .. 35], "a day that a month does not have" `isInfixOf` unwords (rowFor n sout) ] `shouldBe` [27]
      unwords (rowFor 27 sout) `shouldSatisfy` ("it would be FALSE at `one date` = 29 February " `isInfixOf`)

    -- by what the rules do, not by what they are called or where they are from
    it "are proved about where a file has month rules of its own, with what a missing day is to them" $ withZ3 $ do
      Output _ sout _ <- inSeconds 60 (runL4 bin ["prove", ownDatesFixture])
      [ verdictOf n sout | n <- [40, 41, 44, 45, 47] ] `shouldBe` ["proved", "proved", "proved", "proved", "refuted"]
      unwords (rowFor 41 sout) `shouldNotSatisfy` ("a month does not have" `isInfixOf`)
      unwords (rowFor 44 sout) `shouldSatisfy` ("counts as the last day of the month; if it counted as the first day of the next month, it would be FALSE at `one date` = 29 February " `isInfixOf`)
      unwords (rowFor 45 sout) `shouldSatisfy` ("runs on into the next month; if it counted as the last day of the month, it would be FALSE at `one date` = 31 " `isInfixOf`)

    it "are proved about for any time that it is, with TODAY and CURRENTTIME what clocks then show" $ withZ3 $ do
      Output code sout _ <- inSeconds 60 (runL4 bin ["prove", clockFixture])
      code `shouldBe` ExitFailure 2
      [ (n, v) | n <- [21 .. 24] <> [29 .. 32], let v = verdictOf n sout, v /= "proved" ] `shouldBe` []
      [ (n, v) | n <- [36 .. 39] <> [41], let v = verdictOf n sout, v /= "refuted" ] `shouldBe` []
      unwords (rowFor 36 sout) `shouldSatisfy` ("NOW = 31 July 2012 " `isInfixOf`)

    it "are not taken to be within one day, or without a leap second, where they are times" $ withZ3 $ do
      Output _ sout _ <- inSeconds 60 (runL4 bin ["prove", fixtureDir </> "prove" </> "time-outside-the-day.l4"])
      [ verdictOf n sout | n <- [10 .. 12] <> [14, 15] <> [17 .. 21] <> [23, 25, 26] ]
        `shouldBe` (replicate 3 "refuted" <> replicate 2 "unknown" <> replicate 5 "proved" <> ["refuted", "proved", "refuted"])
      -- where only a leap second breaks the claim, that is said, and what to add
      forM_ [14, 15] \n -> forM_ ["the solver takes a leap second at the end of ", "add that `TIME_SECOND` is `LESS THAN 60`"] \said ->
        unwords (rowFor n sout) `shouldSatisfy` (said `isInfixOf`)
      [ verdictOf n sout | n <- [30, 32, 33] ] `shouldBe` replicate 3 "proved"

    it "are read off a moment that is given by the file's time zone, and off one of the rules by its own" $ withZ3 $ do
      Output _ sout _ <- inSeconds 60 (runL4 bin ["prove", momentsFixture])
      [ verdictOf n sout | n <- [36, 37, 42, 43, 44, 45, 49] ] `shouldBe` ["proved", "proved", "refuted", "refuted", "refuted", "refuted", "unknown"]
      unwords (rowFor 42 sout) `shouldSatisfy` ("`a moment` = 11 September 1945 " `isInfixOf`)
      unwords (rowFor 45 sout) `shouldSatisfy` ("`a moment` = 15 January 2025 08:00:00 Asia/Singapore, NOW = 15 January 2025 08:00:00 Asia/Singapore" `isInfixOf`)

    it "are shown as one reads them" $ withZ3 $ do
      Output _ sout _ <- inSeconds 60 (runL4 bin ["prove", datesFixture])
      unwords (rowFor 31 sout) `shouldSatisfy` ("counterexample: `one date` = 31 January 2025 " `isInfixOf`)
      unwords (rowFor 33 sout) `shouldSatisfy` ("TODAY = 29 February 2024" `isInfixOf`)
      unwords (rowFor 34 sout) `shouldSatisfy` ("`the time` = 23:59:59" `isInfixOf`)
      sout `shouldNotSatisfy` ("DATE_FROM_DMY" `isInfixOf`)

    -- The library's `Date` rolls a month below 1 back into the year before (month 0 is December of the year
    -- before, legalese/l4-ide#1625). A reading of it that kept a month below 2 in January would disagree with
    -- the evaluator, whose replay of a counterexample and whose samples of a proof would then show it.
    it "are read with a month below 1 as the evaluator reads them, back into the year before" $ withZ3 $ do
      Output code sout _ <- inSeconds 60 (runL4 bin ["prove", "--solver", "z3", datesMonthBelowOneFixture])
      code `shouldBe` ExitFailure 2
      [ verdictOf n sout | n <- [14, 17, 20, 23, 26, 29] ] `shouldBe` ["holds", "holds", "proved", "proved", "refuted", "proved"]
      unwords (rowFor 26 sout) `shouldSatisfy` ("counterexample: m = -" `isInfixOf`)
      unwords (rowFor 26 sout) `shouldSatisfy` ("the evaluator agrees: the assertion is FALSE there" `isInfixOf`)

  describe "the values that are tried first" $ do
    it "refute an assertion with no solver's answer" $
      withStubSolvers [("z3", Says "unknown" 0)] \_ env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", refundFixture]
        code `shouldBe` ExitFailure 2
        unwords (rowFor 10 sout) `shouldSatisfy` ("the evaluator found this one: the assertion is FALSE there" `isInfixOf`)

    it "refute one that a solver would wrongly say is proved" $
      withStubSolvers [("z3", stubUnsat)] \_ env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", sampleDatesFixture]
        code `shouldBe` ExitFailure 2
        map (`verdictOf` sout) [13, 14, 15] `shouldBe` ["refuted", "refuted", "refuted"]

  describe "the size of a question that nests" $ do
    it "proves eight CONSIDERs nested as subjects" $ withZ3 $ do
      Output code sout _ <- inSeconds 20 (runL4 bin ["prove", "--solver-first", nestedConsiderFixture])
      code `shouldBe` ExitSuccess
      verdictOf 9 sout `shouldBe` "proved"

    it "says so where the rules are too large to write out in full" $
      withStubSolvers [("z3", Says "unknown" 0)] \_ env -> do
        Output code sout _ <- inSeconds 60 (runL4WithEnv (Just env) bin ["prove", "--solver-first", doublingFixture])
        code `shouldBe` ExitFailure 3
        unwords (rowFor 78 sout) `shouldSatisfy` ("the rules it reads are too large to write out in full" `isInfixOf`)

    it "does not prove for every length what a longer list makes FALSE" $ withZ3 $ do
      Output code sout _ <- inSeconds 90 (runL4 bin ["prove", "--solver-first", "--depth", "1", tooLargeListFixture])
      code `shouldBe` ExitFailure 3
      verdictOf 113 sout `shouldBe` "partial"
      sout `shouldNotSatisfy` ("for every length" `isInfixOf`)

  describe "rules that call themselves" $ do
    it "proves what ends by itself, proves the rest as far as the depth, and finds counterexamples" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", recursionFixture]
      code `shouldBe` ExitFailure 2
      map (`verdictOf` sout) [21, 23, 25, 27, 34] `shouldBe` ["proved", "proved", "proved", "refuted", "partial"]
      unwords (rowFor 34 sout) `shouldSatisfy` ("it holds wherever no rule calls itself more than 20 times (raise --depth for more)" `isInfixOf`)
      unwords (rowFor 34 sout) `shouldSatisfy` ("not covered: x = " `isInfixOf`)

    it "proves an assertion about a list for every length of it, and shows a short list where it is false" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", everyLengthFixture]
      code `shouldBe` ExitFailure 2
      map (`verdictOf` sout) [41, 42, 43, 45, 46, 48] `shouldBe` ["proved", "proved", "proved", "refuted", "refuted", "refuted"]
      forM_ [41, 42] \row -> unwords (rowFor row sout) `shouldSatisfy` ("for every length of `the amounts`: it holds for an empty list, and one more item never breaks it" `isInfixOf`)
      unwords (rowFor 43 sout) `shouldSatisfy` ("for every length of `members` of `the household`" `isInfixOf`)
      unwords (rowFor 45 sout) `shouldSatisfy` ("`the amounts` = LIST -1 " `isInfixOf`)

    it "goes as deep as --depth says, and says so in the report" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", "--depth", "3", recursionFixture]
      code `shouldBe` ExitFailure 2
      unwords (rowFor 34 sout) `shouldSatisfy` ("more than 3 times" `isInfixOf`)
      (_, env) <- jsonRun (runner bin) ["prove", "--solver-first", "--json", "--depth", "3", recursionFixture]
      intAt "depth" env `shouldBe` Just 3
      [ stringAt "verdict" a | a <- arrayAt "assertions" env ] `shouldBe` map Just ["proved", "proved", "proved", "refuted", "partial"]

    it "refuses a depth that is no whole number of steps" $ do
      Output code _ serr <- runL4 bin ["prove", "--solver-first", "--depth", "0", recursionFixture]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("--depth" `isInfixOf`)

  it "decides assertions over dates, text, lists, MAYBE and a field with one" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", valuesFixture]
    code `shouldBe` ExitFailure 2
    sout `shouldNotSatisfy` ("DEFECT" `isInfixOf`)
    sout `shouldSatisfy` ("5 #ASSERTs: 4 proved, 1 refuted\n" `isInfixOf`)

  it "says of an assertion that holds whether it says anything about the rules" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", saysNothingFixture]
    code `shouldBe` ExitSuccess
    map (`verdictOf` sout) [9, 11, 13, 15, 26, 28] `shouldBe` replicate 6 "proved"
    unwords (rowFor 9 sout) `shouldSatisfy` ("its condition is never TRUE, so it says nothing about the rules" `isInfixOf`)
    unwords (rowFor 11 sout) `shouldSatisfy` ("it holds whatever the rules say, so it does not test them" `isInfixOf`)
    forM_ [13, 15, 26] \row -> length (rowFor row sout) `shouldBe` 1
    unwords (rowFor 28 sout) `shouldSatisfy` ("the rules never make its condition TRUE, so what comes after IMPLIES is not tested" `isInfixOf`)
    sout `shouldSatisfy` ("6 #ASSERTs: 6 proved, 2 of them say nothing about the rules\n" `isInfixOf`)
    (_, env) <- jsonRun (runner bin) ["prove", "--solver-first", "--json", saysNothingFixture]
    [ stringAt "saysNothing" a /= Nothing | a <- arrayAt "assertions" env ] `shouldBe` [True, True, False, False, False, False]

  it "shows a text no rule writes under a name no rule writes" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", textNamesFixture]
    code `shouldBe` ExitFailure 2
    map (`verdictOf` sout) [5, 6, 7] `shouldBe` replicate 3 "refuted"
    unwords (rowFor 5 sout) `shouldSatisfy` ("`the code` = \"other text 1\"" `isInfixOf`)

  -- A request is never made, so what depends on its reply is not known, and is
  -- not said to raise.
  it "leaves open what depends on the reply to a request" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", requestsFixture]
    code `shouldBe` ExitFailure 3
    verdictOf 26 sout `shouldBe` "unknown"
    unwords (rowFor 26 sout) `shouldSatisfy` ("no solver can work out `FETCH` in `the reply`" `isInfixOf`)

  it "ignores a field nothing reads, whatever its type, and says so" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", unreadFieldFixture]
    code `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("ignored, as no rule asked about reads it: `scoring` (FUNCTION" `isInfixOf`)

  -- What a text function gives is not worked out, but it always gives
  -- something. REPLACE of an empty text does not, and only a field's own values
  -- show that, though the field is read by nothing the solver is given.
  it "proves what holds whatever a text function gives, and tries the texts it is given" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver-first", textFunctionsFixture]
    code `shouldBe` ExitFailure 2
    map (`verdictOf` sout) [22, 24, 26, 28, 30, 32, 34]
      `shouldBe` ["proved", "proved", "proved", "refuted", "unknown", "refuted", "refuted"]
    unwords (rowFor 32 sout) `shouldSatisfy` ("Division by zero" `isInfixOf`)
    unwords (rowFor 34 sout) `shouldSatisfy` ("the evaluator found this one: the assertion raises there: REPLACE expects a text to look for" `isInfixOf`)
    sout `shouldNotSatisfy` ("ignored" `isInfixOf`)

  -- A file with an error is decided where it is sound, and says what is not.
  it "leaves out what has an error and what reads it, names both, decides the rest, and exits 1" $ withZ3 $ do
    Output code sout serr <- runL4 bin ["prove", "--solver-first", partsFixture]
    code `shouldBe` ExitFailure 1
    serr `shouldSatisfy` ("type-mismatch" `isInfixOf`)
    serr `shouldSatisfy` ("could not be checked in full" `isInfixOf`)
    sout `shouldSatisfy` ("`the wrong rule`" `isInfixOf`)
    sout `shouldSatisfy` ("it reads `the wrong rule`, which is left out" `isInfixOf`)
    verdictOf 19 sout `shouldBe` "proved"
    (_, env) <- jsonRun (runner bin) ["prove", "--solver-first", "--json", partsFixture]
    [ stringAt "name" l | l <- arrayAt "leftOut" env ] `shouldBe` map Just ["`the wrong rule`", "`reads the wrong rule`", "#ASSERT"]

  describe "--all" $ do
    it "asks about every rule with an input, with no #ASSERT in the file" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", "--all", everyRuleFixture]
      code `shouldBe` ExitFailure 2
      map (`verdictOf` sout) [3, 7, 13] `shouldBe` ["proved", "refuted", "proved"]
      unwords (rowFor 7 sout) `shouldSatisfy` ("the evaluator agrees: the rule raises there: Division by zero" `isInfixOf`)
      unwords (rowFor 13 sout) `shouldSatisfy` ("it is never FALSE: TRUE is the only answer it gives" `isInfixOf`)
      sout `shouldSatisfy` ("3 rules: 2 proved, 1 refuted\n" `isInfixOf`)
      (_, env) <- jsonRun (runner bin) ["prove", "--solver-first", "--json", "--all", everyRuleFixture]
      [ (stringAt "rule" r, stringAt "verdict" r) | r <- arrayAt "rules" env ]
        `shouldBe` [ (Just "is large", Just "proved"), (Just "share each", Just "refuted"), (Just "is any number", Just "proved") ]

    it "shows where a rule REFUSEs, and with what reason, but not where it never does" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", "--all", refusesFixture]
      code `shouldBe` ExitSuccess
      unwords (rowFor 4 sout) `shouldSatisfy` ("it REFUSEs at age = 0: minors are not covered" `isInfixOf`)
      unwords (rowFor 4 sout) `shouldSatisfy` ("it is never TRUE: FALSE is the only answer it gives" `isInfixOf`)
      length (rowFor 9 sout) `shouldBe` 1
      unwords (rowFor 13 sout) `shouldSatisfy` ("it REFUSEs at month = 0: YMD: the month is not a whole number from 1 to 12" `isInfixOf`)

    it "goes by what ends a rule first, a REFUSE, a division by 0 or the last step it follows" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", "--all", firstStopFixture]
      code `shouldBe` ExitFailure 2
      map (`verdictOf` sout) [7, 13, 20, 28, 38] `shouldBe` ["proved", "refuted", "refuted", "proved", "proved"]
      unwords (rowFor 7 sout) `shouldSatisfy` ("it REFUSEs at n = 0: nothing to share" `isInfixOf`)
      unwords (rowFor 38 sout) `shouldSatisfy` ("for every length of `answers`" `isInfixOf`)
      verdictOf 47 sout `shouldBe` "partial"
      unwords (rowFor 47 sout) `shouldSatisfy` ("it holds wherever the rules answer rather than REFUSE" `isInfixOf`)

    it "is pointed to by a file with nothing to prove" $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", everyRuleFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("no #ASSERT in this file (--all asks about every rule instead)" `isInfixOf`)

  describe "the check of a proof" $ do
    it "asks the evaluator at values of a record nested three deep, and not at none" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", nestedDeepFixture]
      code `shouldBe` ExitSuccess
      verdictOf 16 sout `shouldBe` "proved"
      json <- proveJson bin Nothing nestedDeepFixture
      pointsAt 16 json `shouldSatisfy` maybe False (> 0)

    -- An assertion over a type with no value: a proof could not be checked, so
    -- none is given (z3 itself, asked, rejects the type as not well-founded,
    -- which used to be reported as a DEFECT). The solver is not asked:
    -- the stub that says `unsat` is the evidence, a z3 that would have said so.
    it "does not report a proof it had no value to check, and does not ask the solver for one" $
      withStubSolvers [("z3", stubUnsat)] \dir env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", "--solver-first", noValuesFixture]
        code `shouldBe` ExitFailure 3
        verdictOf 10 sout `shouldBe` "unknown"
        unwords (rowFor 10 sout) `shouldSatisfy` ("the type `Forever` contains itself and has no other form, which the solver cannot represent" `isInfixOf`)
        wasAsked dir "z3" `shouldReturn` False

    it "gives the same answer with the real solver, where it used to be a DEFECT" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", noValuesFixture]
      code `shouldBe` ExitFailure 3
      verdictOf 10 sout `shouldBe` "unknown"
      sout `shouldNotSatisfy` ("DEFECT" `isInfixOf`)

    -- a type with no values held in a field of one that has some: z3 rejects the
    -- whole script, so the check has to look through the fields
    it "refuses a type with no values held in a field of a type that has values, as unknown" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", noValueFieldFixture]
      code `shouldBe` ExitFailure 3
      verdictOf 17 sout `shouldBe` "unknown"
      unwords (rowFor 17 sout) `shouldSatisfy` ("the type `Loop` contains itself and has no other form, which the solver cannot represent" `isInfixOf`)
      sout `shouldNotSatisfy` ("DEFECT" `isInfixOf`)

    it "decides both assertions about a record with a part that raises and that nothing reads" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", raisingFieldFixture]
      code `shouldBe` ExitFailure 2
      map (`verdictOf` sout) [15, 16] `shouldBe` ["refuted", "proved"]

  secondSolverSpec bin

  limitsSpec bin

-- | What stops an evaluation, a solver and l4 itself: unstable's limits, kept
-- when this command became main's.
limitsSpec :: FilePath -> Spec
limitsSpec bin = describe "what stops it" $ do
  let run env args = runL4WithEnv (Just env) bin ("prove" : "--solver-first" : args)
      within60 args = runL4Within 60 bin args >>= \case
        Just out -> pure (unixOutput out)
        Nothing -> expectationFailure "l4 did not finish within 60 s" >> fail "l4 did not finish within 60 s"
      unknownReply = Says "unknown\n((l4_x 0.0) (l4.defined true) (l4.goal true))" 0

  it "says in --help that an evaluation stopped at --eval-timeout or --max-eval-memory-mb gives status 1, and it does" $ do
    Output _ help _ <- runL4 bin ["prove", "--help"]
    unwords (words help) `shouldSatisfy` ("went past --eval-timeout or --max-eval-memory-mb" `isInfixOf`)
    Output code sout _ <- within60 ["prove", "--eval-timeout", "1", "--max-eval-memory-mb", "200", evalLimitFixture]
    code `shouldBe` ExitFailure 1
    verdictOf 10 sout `shouldBe` "unknown"
    unwords (rowFor 10 sout) `shouldSatisfy` ("the evaluator stopped at a limit before it could decide it" `isInfixOf`)

  -- legalese/l4-ide#1322: this rule took 5 GB in 11 seconds. Only its own
  -- assertion is unknown for it, and the row says how to allow more.
  it "stops an evaluation that uses too much memory though no limit was given, and answers the other assertions" $ withZ3 $ do
    Output code sout serr <- within60 ["prove", evalLimitAfterFixture]
    code `shouldBe` ExitFailure 2
    map (`verdictOf` sout) [11, 12, 18] `shouldBe` ["proved", "refuted", "unknown"]
    unwords (words (unwords (rowFor 18 sout))) `shouldSatisfy` ("it used more than 2048 MB of memory." `isInfixOf`)
    unwords (words (unwords (rowFor 18 sout))) `shouldSatisfy` ("--max-memory-mb N to change the limit, and --max-memory-mb none to remove it" `isInfixOf`)
    serr `shouldNotSatisfy` ("I stopped the run" `isInfixOf`)

  it "takes another memory limit from --max-memory-mb, and none, and refuses 0" $ withZ3 $ do
    Output code sout _ <- within60 ["prove", "--max-memory-mb", "200", evalLimitFixture]
    code `shouldBe` ExitFailure 3
    unwords (rowFor 10 sout) `shouldSatisfy` ("used more than 200 MB of memory" `isInfixOf`)
    -- with no such limit, the next one stops it
    Output _ _ serr <- within60 ["prove", "--max-memory-mb", "none", "--eval-timeout", "1", evalLimitFixture]
    serr `shouldSatisfy` ("took longer than 1 second (--eval-timeout)" `isInfixOf`)
    Output code' _ serr' <- runL4 bin ["prove", "--max-memory-mb", "0", evalLimitFixture]
    code' `shouldNotBe` ExitSuccess
    serr' `shouldSatisfy` ("expected a whole number above 0, or none" `isInfixOf`)

  it "ends a trial that goes past a limit of the evaluator, and not the run" $
    withStubSolvers [("z3", ByPosition [("trial-limit.l4:54:", unknownReply)] stubUnsat)] \_ env -> do
      Output code sout _ <- run env [trialLimitFixture, "--max-eval-memory-mb", "1000"]
      code `shouldBe` ExitFailure 3
      map (`verdictOf` sout) [54, 59] `shouldBe` ["unknown", "proved"]

  it "gives a trial no longer than a solver" $
    withStubSolvers [("z3", unknownReply)] \_ env -> do
      started <- getCurrentTime
      Output _ sout _ <- run env [trialLimitFixture, "--timeout", "1"]
      verdictOf 54 sout `shouldBe` "unknown"
      ended <- getCurrentTime
      -- without a limit it tries some thirty values, at three seconds each or so
      realToFrac (diffUTCTime ended started) `shouldSatisfy` (< (25 :: Double))

  describe "is stopped, with whatever it started, when l4 ends" $ do
    let endedBy what (l4Itself :: [String] -> CreateProcess) stubborn seconds end expected = it what $
          withHangingZ3 stubborn \dir env -> do
            let started = doesFileExist (dir </> "z3.pids") >>= \there ->
                  if there then words <$> readUtf8 (dir </> "z3.pids") else pure []
                stopAll = started >>= \pids -> unless (null pids) $
                  void (readProcessWithExitCode "sh" ["-c", "kill -9 " <> unwords pids] "")
                l4With = (l4Itself ["prove", "--solver", "z3", "--timeout", seconds, secondMixedFixture])
                  { env = Just env, std_in = NoStream, std_out = CreatePipe, std_err = CreatePipe }
            code <- (`onException` stopAll) $ withCreateProcess l4With \_ _ _ l4 -> do
              soon "a solver to work" $ started >>= \pids -> do
                -- the last one started, as the first may have had its time
                working <- mapM running (drop (length pids - 2) pids)
                pure (if length working == 2 && and working then Just () else Nothing)
              () <- end l4
              ended <- soon "l4 to end" (getProcessExitCode l4)
              soon "every solver to be gone" $ started >>= \pids -> do
                working <- mapM running pids
                pure (if or working then Nothing else Just ())
              pure ended
            expected code
        plainly = proc bin
        -- as @nohup@ does, and without its file for the output
        ignoringHup args = proc "/bin/sh" (["-c", "trap '' HUP; exec \"$0\" \"$@\"", bin] <> args)
        signalled sig l4 = getPid l4 >>= \case
          Just pid -> callProcess "sh" ["-c", "p=" <> show pid <> "; kill -" <> sig <> " $p"]
          Nothing -> expectationFailure "l4 ended before it was sent a signal"
    endedBy "by its time limit" plainly True "2" (const (pure ())) (`shouldBe` ExitFailure 3)
    endedBy "by Ctrl-C" plainly True "80" (signalled "INT") (`shouldBe` ExitFailure (-2))
    endedBy "by Ctrl-C twice" plainly True "80" (signalled "INT $p; kill -INT") (`shouldBe` ExitFailure (-2))
    -- l4 ends as the signal would have ended it
    forM_ [("SIGTERM", "TERM", 15), ("SIGHUP", "HUP", 1)] \(name, sig, number) -> around_ withHangupHeard do
      endedBy ("by " <> name) plainly True "80" (signalled sig) (`shouldBe` ExitFailure (-number))
      endedBy ("by " <> name <> ", with a solver that stops when it is asked") plainly False "80" (signalled sig) (`shouldBe` ExitFailure (-number))
    endedBy "by its time limit, and not by a SIGHUP it was told to ignore" ignoringHup True "2" (signalled "HUP") (`shouldBe` ExitFailure 3)


  -- z3 is started with a memory limit, and says so when it stops at it: what
  -- it prints is `(error "out of memory")`, on standard error, and its status is
  -- 101 (z3 4.16.0, measured on the question that took it past 4 GB).
  it "starts z3 with a memory limit, and reports its running out of it as unknown, naming the limit" $
    withStubSolvers [("z3", SaysOnStderr "(error \"out of memory\")" 101)] \dir env -> do
      Output code sout _ <- run env [secondHoldsFixture]
      code `shouldBe` ExitFailure 3
      verdictOf 6 sout `shouldBe` "unknown"
      unwords (rowFor 6 sout) `shouldSatisfy` ("the solver ran out of memory (limit 2048 MB)" `isInfixOf`)
      sout `shouldNotSatisfy` ("ENCODING DEFECT" `isInfixOf`)
      readUtf8 (dir </> "z3.args") >>= (`shouldSatisfy` ("-memory:2048" `isInfixOf`))

  it "gives z3 the memory that Z3_MEMORY_MB says, and names that limit" $
    withStubSolvers [("z3", SaysOnStderr "(error \"out of memory\")" 101)] \dir env -> do
      Output code sout _ <- run (("Z3_MEMORY_MB", "512") : env) [secondHoldsFixture]
      code `shouldBe` ExitFailure 3
      unwords (rowFor 6 sout) `shouldSatisfy` ("the solver ran out of memory (limit 512 MB)" `isInfixOf`)
      readUtf8 (dir </> "z3.args") >>= (`shouldSatisfy` ("-memory:512" `isInfixOf`))

  it "stops where Z3_MEMORY_MB is no number of megabytes, and asks no solver" $
    withStubSolvers [("z3", stubUnsat)] \dir env ->
      forM_ ["0", "-1", "2g", "99999999"] \bad -> do
        Output code _ serr <- run (("Z3_MEMORY_MB", bad) : env) [secondHoldsFixture]
        code `shouldBe` ExitFailure 1
        serr `shouldSatisfy` (("Z3_MEMORY_MB is set to " <> bad) `isInfixOf`)
        wasAsked dir "z3" `shouldReturn` False

  it "decides a claim about a month of a million, which the closed-form Date counts" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", datesBigMonthFixture]
    code `shouldBe` ExitFailure 2
    map (`verdictOf` sout) [12, 14] `shouldBe` ["proved", "refuted"]
    unwords (rowFor 14 sout) `shouldSatisfy` ("counterexample: m = 1000000" `isInfixOf`)
    sout `shouldNotSatisfy` ("ENCODING DEFECT" `isInfixOf`)

-- | Ask every twentieth of a second, for half a minute at most.
soon :: String -> IO (Maybe a) -> IO a
soon what ask = go (600 :: Int)
 where
  go n = ask >>= \case
    Just a -> pure a
    Nothing | n > 0 -> threadDelay 50000 *> go (n - 1)
    Nothing -> expectationFailure ("waited half a minute for " <> what) *> fail what

-- | Is there a process of this id? One that has ended and that nobody has asked about does not count.
running :: String -> IO Bool
running pid = do
  (there, _, _) <- readProcessWithExitCode "sh" ["-c", "kill -0 " <> pid] ""
  (_, state, _) <- readProcessWithExitCode "sh" ["-c", "ps -o stat= -p " <> pid] ""
  pure (there == ExitSuccess && not ("Z" `isPrefixOf` state))

-- | Run the body with a stand-in @z3@ that never answers and leaves the work to a
-- program of its own, both process ids a line of @DIR/z3.pids@; with @stubborn@ the
-- two take no notice of a request to stop. It is a shell script, so the examples
-- are left out on Windows.
withHangingZ3 :: Bool -> (FilePath -> [(String, String)] -> IO ()) -> IO ()
withHangingZ3 stubborn body
  | os == "mingw32" = pendingWith "the hanging stub is a POSIX shell script"
  | otherwise = withSystemTempDirectory "l4-prove-hang" \dir -> do
      let stubBin = dir </> "bin"
          z3 = stubBin </> "z3"
      createDirectory stubBin
      sleep <- maybe (pure "/bin/sleep") makeAbsolute =<< findExecutable "sleep"
      writeFile z3 $ unlines $
        [ "#!/bin/sh"
        , "case \" $* \" in *' --version '*) echo 'stub-z3 version 0'; exit 0;; esac" ]
        <> [ "trap '' TERM HUP INT" | stubborn ] <>
        [ "'" <> sleep <> "' 90 &", "echo $$ $! >> '" <> (dir </> "z3.pids") <> "'", "wait" ]
      perms <- getPermissions z3
      setPermissions z3 (setOwnerExecutable True perms)
      env <- envWithPath stubBin
      body dir env

-- | smucclaw/l4-ide#1098: where z3 gives no answer, cvc5 is asked the same
-- question. second-holds.l4 and second-fails.l4 have their one #ASSERT on
-- line 6; second-mixed.l4 has three, on lines 6, 7 and 8.
secondSolverSpec :: FilePath -> Spec
secondSolverSpec bin = describe "a second solver (smucclaw/l4-ide#1098)" $ do
  -- The replies are what cvc5 1.4.2 printed for the emitted scripts of this
  -- suite's fixtures (measured 2026-11-25), with the values changed to suit
  -- each test: symbols that need no bars printed without them, a negative
  -- fraction as `(/ (- 3) 4)`, and after `unsat` an error for the script's
  -- closing get-value, on standard output, with exit status 0.
  let run env args = runL4WithEnv (Just env) bin ("prove" : "--solver-first" : args)
      unknownReply = Says "unknown\n((l4_x 0.0) (l4.defined true) (l4.goal true))" 0
      unsatReply = stubUnsat
      -- a counterexample to second-fails.l4
      cvc5Refutes = Says "sat\n((l4_x (/ (- 1) 3)) (l4.defined true) (l4.goal false))" 0
      -- a "counterexample" at which second-fails.l4 holds: a wrong model
      cvc5Wrong = Says "sat\n((l4_x 1.0) (l4.defined true) (l4.goal true))" 0

  it "asks cvc5 the same script when z3 says unknown, and reports cvc5's proof as proved, naming it" $
    withStubSolvers [("z3", unknownReply), ("cvc5", unsatReply)] \dir env -> do
      Output code sout _ <- run env [secondHoldsFixture]
      code `shouldBe` ExitSuccess
      verdictOf 6 sout `shouldBe` "proved"
      unwords (rowFor 6 sout) `shouldSatisfy` ("proved by cvc5 after z3 gave no answer: the solver said unknown" `isInfixOf`)
      sout `shouldSatisfy` ("second solver: stub-cvc5 version 0, asked where z3 gave no answer: 1 question" `isInfixOf`)
      -- the same bytes, and the same text as --emit-smt writes (each with the
      -- platform's newline)
      z3In <- readUtf8 (dir </> "z3.in")
      cvc5In <- readUtf8 (dir </> "cvc5.in")
      cvc5In `shouldBe` z3In
      withSystemTempDirectory "l4-prove-smt" \out -> do
        Output emitCode _ _ <- run env [secondHoldsFixture, "--emit-smt", out]
        emitCode `shouldBe` ExitSuccess
        emitted <- readUtf8 (out </> "second-holds-6-1.smt2")
        unixNewlines cvc5In `shouldBe` unixNewlines emitted
      -- cvc5 reads the script on standard input, told its language (z3's
      -- `-smt2 -in` would be refused), and told to print each model value
      -- in full: otherwise it abbreviates a repeated part with `let`, which
      -- the model reader does not read (see "with the real cvc5" below)
      readUtf8 (dir </> "cvc5.args") `shouldReturn` "--lang=smt2 --dag-thresh=0 --tlimit=15000\n"

  it "reads cvc5's unsat even when what follows it cannot be read" $
    withStubSolvers [("z3", unknownReply), ("cvc5", Says "unsat\n(error \"this line is cut off" 1)] \_ env -> do
      Output code sout _ <- run env [secondHoldsFixture]
      code `shouldBe` ExitSuccess
      verdictOf 6 sout `shouldBe` "proved"

  it "asks cvc5 when z3 runs out of time, giving cvc5 the full --timeout" $
    withStubSolvers [("z3", Hangs), ("cvc5", unsatReply)] \_ env -> do
      Output code sout _ <- run env [secondHoldsFixture, "--timeout", "1"]
      code `shouldBe` ExitSuccess
      verdictOf 6 sout `shouldBe` "proved"
      unwords (rowFor 6 sout) `shouldSatisfy` ("proved by cvc5 after z3 gave no answer: timeout after 1s" `isInfixOf`)

  -- The replay holds whichever solver answered: a counterexample is reported only
  -- once the evaluator, run at cvc5's values, agrees.
  it "reads a counterexample in cvc5's model format and replays it through the evaluator" $
    withStubSolvers [("z3", unknownReply), ("cvc5", cvc5Refutes)] \_ env -> do
      Output code sout _ <- run env [secondFailsFixture]
      code `shouldBe` ExitFailure 2
      verdictOf 6 sout `shouldBe` "refuted"
      unwords (rowFor 6 sout) `shouldSatisfy` ("counterexample: x = -1 " `isInfixOf`) -- a simpler one than cvc5's
      unwords (rowFor 6 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)
      unwords (rowFor 6 sout) `shouldSatisfy` ("refuted by cvc5 after z3 gave no answer" `isInfixOf`)

  it "reports a cvc5 model the evaluator rejects as a DEFECT, naming cvc5, and exits 4" $
    withStubSolvers [("z3", unknownReply), ("cvc5", cvc5Wrong)] \_ env -> do
      Output code sout _ <- run env [secondFailsFixture]
      code `shouldBe` ExitFailure 4
      verdictOf 6 sout `shouldBe` "DEFECT"
      unwords (rowFor 6 sout) `shouldSatisfy` ("but the evaluator says it holds there" `isInfixOf`)
      unwords (rowFor 6 sout) `shouldSatisfy` ("answered by cvc5 after z3 gave no answer" `isInfixOf`)

  -- ... and a proof only once the evaluator says TRUE at every sample point.
  -- second-fails.l4 is FALSE below zero, so a cvc5 that says unsat is wrong.
  it "checks cvc5's proof at the sample points, as z3's, and reports a wrong one as a DEFECT" $
    withStubSolvers [("z3", unknownReply), ("cvc5", unsatReply)] \_ env -> do
      Output code sout _ <- run env [secondFailsFixture]
      code `shouldBe` ExitFailure 4
      verdictOf 6 sout `shouldBe` "DEFECT"
      unwords (rowFor 6 sout) `shouldSatisfy` ("the solver proved it, but at" `isInfixOf`)
      unwords (rowFor 6 sout) `shouldSatisfy` ("answered by cvc5 after z3 gave no answer" `isInfixOf`)

  -- An answer that still leaves the verdict unknown is not "answered": the
  -- row says what cvc5 said, and the line above it why that is not a verdict.
  it "says what cvc5 answered when its answer still leaves the assertion unknown" $
    withStubSolvers
      [ ("z3", unknownReply)
      , ("cvc5", Says "sat\n((l4_x (root-obj (+ (^ x 2) (- 2)) 1)) (l4.defined true) (l4.goal false))" 0) ] \_ env -> do
      -- (a claim that is TRUE at every value tried: one that is not is refuted there)
      Output code sout _ <- run env [secondHoldsFixture]
      code `shouldBe` ExitFailure 3
      verdictOf 6 sout `shouldBe` "unknown"
      unwords (rowFor 6 sout) `shouldSatisfy` ("model value not a rational" `isInfixOf`)
      unwords (rowFor 6 sout) `shouldSatisfy` ("cvc5 said sat after z3 gave no answer: the solver said unknown" `isInfixOf`)
      unwords (rowFor 6 sout) `shouldNotSatisfy` ("answered by" `isInfixOf`)

  it "names both solvers' reasons when neither answers, and exits 3" $
    withStubSolvers [("z3", unknownReply), ("cvc5", Hangs)] \dir env -> do
      Output code sout _ <- run env [secondHoldsFixture, "--timeout", "1"]
      code `shouldBe` ExitFailure 3
      verdictOf 6 sout `shouldBe` "unknown"
      -- z3's reason first, worded as it was before there was a second solver
      take 1 (detailsOf 6 sout) `shouldBe` ["the solver said unknown"]
      unwords (rowFor 6 sout) `shouldSatisfy` ("cvc5, asked next, gave no answer either: timeout after 1s" `isInfixOf`)
      wasAsked dir "cvc5" `shouldReturn` True

  -- Installing cvc5 must not turn an unknown into a failure of cvc5's own:
  -- only a disagreement with the evaluator (above) is a defect.
  it "counts output from cvc5 that it cannot read as no answer, not as a DEFECT" $
    -- the shape of cvc5's reply to a script it cannot parse (measured)
    withStubSolvers [("z3", unknownReply), ("cvc5", Says "(error \"Parse Error: <stdin>:2.12: Symbol 'q' not declared as a variable\")" 1)] \_ env -> do
      Output code sout _ <- run env [secondHoldsFixture]
      code `shouldBe` ExitFailure 3
      verdictOf 6 sout `shouldBe` "unknown"
      unwords (rowFor 6 sout) `shouldSatisfy` ("cvc5, asked next, gave no answer either: could not read its output" `isInfixOf`)

  it "without cvc5, reports z3's unknown exactly as before, and says once that it was not retried" $
    withStubSolvers [("z3", unknownReply)] \_ env -> do
      Output code sout _ <- run env [secondHoldsFixture]
      code `shouldBe` ExitFailure 3
      verdictOf 6 sout `shouldBe` "unknown"
      detailsOf 6 sout `shouldBe` ["the solver said unknown", "the evaluator tried 12 points, and it holds at each"]
      sout `shouldSatisfy` ("second solver: none found (set CVC5_EXE or put cvc5 on PATH), so 1 question z3 gave no answer to was not retried" `isInfixOf`)

  -- A file with several obligations: z3 answers the one on line 7, and
  -- gives no answer to those on lines 6 and 8.
  it "asks cvc5 only about the obligations z3 gave no answer to, and starts it once" $
    withStubSolvers
      [ ("z3", ByPosition [("second-mixed.l4:7:", unsatReply)] unknownReply)
      , ("cvc5", unsatReply) ] \dir env -> do
      Output code sout _ <- run env [secondMixedFixture]
      code `shouldBe` ExitSuccess
      map (`verdictOf` sout) [6, 7, 8] `shouldBe` ["proved", "proved", "proved"]
      unwords (rowFor 6 sout) `shouldSatisfy` ("proved by cvc5 after z3 gave no answer: the solver said unknown" `isInfixOf`)
      rowFor 7 sout `shouldSatisfy` ((== 1) . length)
      unwords (rowFor 8 sout) `shouldSatisfy` ("proved by cvc5 after z3 gave no answer: the solver said unknown" `isInfixOf`)
      sout `shouldSatisfy` ("second solver: stub-cvc5 version 0, asked where z3 gave no answer: 2 questions" `isInfixOf`)
      timesAsked dir "z3" `shouldReturn` 3
      timesAsked dir "cvc5" `shouldReturn` 2
      timesStarted dir "cvc5" `shouldReturn` 1

  it "without cvc5, counts in one line every obligation z3 gave no answer to" $
    withStubSolvers [("z3", ByPosition [("second-mixed.l4:7:", unsatReply)] unknownReply)] \_ env -> do
      Output code sout _ <- run env [secondMixedFixture]
      code `shouldBe` ExitFailure 3
      map (`verdictOf` sout) [6, 7, 8] `shouldBe` ["unknown", "proved", "unknown"]
      detailsOf 6 sout `shouldBe` ["the solver said unknown", "the evaluator tried 12 points, and it holds at each"]
      sout `shouldSatisfy` ("second solver: none found (set CVC5_EXE or put cvc5 on PATH), so 2 questions z3 gave no answer to were not retried" `isInfixOf`)
      length (filter ("second solver" `isPrefixOf`) (map (dropWhile (== ' ')) (lines sout))) `shouldBe` 1

  it "never starts cvc5 when z3 answers every obligation" $
    withStubSolvers [("z3", unsatReply), ("cvc5", unsatReply)] \dir env -> do
      Output code sout _ <- run env [secondMixedFixture]
      code `shouldBe` ExitSuccess
      sout `shouldNotSatisfy` ("second solver" `isInfixOf`)
      timesStarted dir "cvc5" `shouldReturn` 0
      -- the record works: z3 was started, and asked about all three
      timesStarted dir "z3" `shouldReturn` 1
      timesAsked dir "z3" `shouldReturn` 3

  -- z3 is read as strictly as before there was a second solver: output it
  -- cannot read is a DEFECT, and cvc5 is not asked. A z3 that cannot
  -- be started, runs out of time, says unknown, or stops with a failure status
  -- and nothing on standard output has given no answer: that is not a fault of
  -- the encoding, so the row says what happened and the next solver is asked.
  it "reports a z3 that exits with no output as unknown, naming its exit status, and asks cvc5 as after a timeout" $
    withStubSolvers [("z3", Says "" 134), ("cvc5", unsatReply)] \dir env -> do
      Output code sout _ <- run env [secondHoldsFixture]
      code `shouldBe` ExitSuccess
      verdictOf 6 sout `shouldBe` "proved"
      unwords (rowFor 6 sout) `shouldSatisfy` ("the solver exited with status 134 and printed nothing" `isInfixOf`)
      wasAsked dir "cvc5" `shouldReturn` True

  it "reports a z3 that crashes with no output and no cvc5 to ask as unknown, not as a DEFECT" $
    withStubSolvers [("z3", Says "" 139)] \_ env -> do
      Output code sout _ <- run env [secondHoldsFixture]
      code `shouldBe` ExitFailure 3
      verdictOf 6 sout `shouldBe` "unknown"
      unwords (rowFor 6 sout) `shouldSatisfy` ("the solver exited with status 139 and printed nothing" `isInfixOf`)
      sout `shouldNotSatisfy` ("DEFECT" `isInfixOf`)

  -- How a solver stopped is read before what it printed: a solver that died
  -- has not answered, whatever it got as far as printing. (Real z3 exits 1
  -- after the `(error ...)` it prints beside an `unsat`, so statuses 0 and 1
  -- are those of a solver that answered.)
  describe "a solver that prints part of an answer and then stops" $ do
    let askedOnce reply body = withStubSolvers [("z3", reply)] \dir env -> do
          out <- run env [secondHoldsFixture]
          body dir out
        unknownNotDefect (Output code sout _) what = do
          code `shouldBe` ExitFailure 3
          verdictOf 6 sout `shouldBe` "unknown"
          unwords (rowFor 6 sout) `shouldSatisfy` (what `isInfixOf`)
          sout `shouldNotSatisfy` ("DEFECT" `isInfixOf`)

    it "gives no answer after `sat` and then a crash, and says what it printed" $
      askedOnce (Says "sat" 139) \_ o -> unknownNotDefect o "the solver exited with status 139 after printing part of an answer"

    it "gives no answer after the start of a model and then a crash" $
      askedOnce (Says "sat\n((|l4_x| 0.0)\n (|l4.def" 139) \_ o -> unknownNotDefect o "the solver exited with status 139 after printing part of an answer"

    it "gives no answer after `unsat` and then a crash, and is not read as unsat" $
      askedOnce (Says "unsat\n(error \"cannot get value unless after a SAT or UNKNOWN response.\")" 139) \_ o -> do
        unknownNotDefect o "the solver exited with status 139 after printing part of an answer"
        let Output _ sout _ = o
        sout `shouldNotSatisfy` ("proved " `isInfixOf`)

    it "reports `sat` and then running out of memory as running out of memory, naming the limit" $
      askedOnce (SaysBoth "sat" "(error \"out of memory\")" 101) \_ o -> unknownNotDefect o "the solver ran out of memory (limit 2048 MB)"

    it "gives no answer when it exits normally and prints nothing" $
      askedOnce (Says "" 0) \_ o -> unknownNotDefect o "the solver exited normally and printed nothing"

    it "asks cvc5 after any of these, as after a timeout" $
      withStubSolvers [("z3", Says "sat" 139), ("cvc5", unsatReply)] \dir env -> do
        Output code sout _ <- run env [secondHoldsFixture]
        code `shouldBe` ExitSuccess
        verdictOf 6 sout `shouldBe` "proved"
        wasAsked dir "cvc5" `shouldReturn` True

    -- the status of real z3 beside an unsat: the answer is read
    it "still reads an unsat from a solver that exits 1 after the error beside it, as z3 does" $
      askedOnce (Says "unsat\n(error \"line 9 column 42: model is not available\")" 1) \_ (Output code sout _) -> do
        code `shouldBe` ExitSuccess
        verdictOf 6 sout `shouldBe` "proved"

  -- z3 is started with a memory limit, and says so when it stops at it: what
  -- it prints is `(error "out of memory")`, on standard error, and its status is
  -- 101 (z3 4.16.0, measured on the question that took it past 4 GB).
  it "starts z3 with a memory limit, and reports its running out of it as unknown, naming the limit" $
    withStubSolvers [("z3", SaysOnStderr "(error \"out of memory\")" 101)] \dir env -> do
      Output code sout _ <- run env [secondHoldsFixture]
      code `shouldBe` ExitFailure 3
      verdictOf 6 sout `shouldBe` "unknown"
      unwords (rowFor 6 sout) `shouldSatisfy` ("the solver ran out of memory (limit 2048 MB)" `isInfixOf`)
      sout `shouldNotSatisfy` ("DEFECT" `isInfixOf`)
      readUtf8 (dir </> "z3.args") `shouldReturn` "-smt2 -in -memory:2048 -T:15\n"

  -- Z3_MEMORY_MB sets another limit, for a machine with less memory to spare,
  -- and the row names the limit z3 was given.
  it "gives z3 the memory limit Z3_MEMORY_MB sets, and names it when z3 stops at it" $
    withStubSolvers [("z3", SaysOnStderr "(error \"out of memory\")" 101)] \dir env -> do
      Output code sout _ <- run (("Z3_MEMORY_MB", "1024") : env) [secondHoldsFixture]
      code `shouldBe` ExitFailure 3
      verdictOf 6 sout `shouldBe` "unknown"
      unwords (rowFor 6 sout) `shouldSatisfy` ("the solver ran out of memory (limit 1024 MB)" `isInfixOf`)
      readUtf8 (dir </> "z3.args") `shouldReturn` "-smt2 -in -memory:1024 -T:15\n"

  -- A limit that was asked for is not guessed at: a value that is not a whole
  -- number of megabytes is refused, as a Z3_EXE that names nothing is.
  it "refuses a Z3_MEMORY_MB that is not a whole number of megabytes from 1 to 1048576, before z3 is run" $
    forM_ ["0", "lots", "1.5", "-1", " 1024", "1048577", "99999999999999999999"] \v ->
      withStubSolvers [("z3", unsatReply)] \dir env -> do
        Output code _ serr <- run (("Z3_MEMORY_MB", v) : env) [secondHoldsFixture]
        code `shouldBe` ExitFailure 1
        serr `shouldSatisfy` (("Z3_MEMORY_MB is set to " <> v <> ", which is not a whole number of megabytes from 1 to 1048576") `isInfixOf`)
        timesStarted dir "z3" `shouldReturn` 0

  -- ... and cvc5, which `l4 prove` gives no limit, is then given the script z3
  -- stopped on, as the help and the page say.
  it "asks cvc5 when z3 runs out of memory, giving it the very script z3 stopped on and no memory limit" $
    withStubSolvers [("z3", SaysOnStderr "(error \"out of memory\")" 101), ("cvc5", unsatReply)] \dir env -> do
      Output code sout _ <- run env [secondHoldsFixture]
      code `shouldBe` ExitSuccess
      verdictOf 6 sout `shouldBe` "proved"
      unwords (rowFor 6 sout) `shouldSatisfy` ("proved by cvc5 after z3 gave no answer: the solver ran out of memory" `isInfixOf`)
      z3Script <- readUtf8 (dir </> "z3.in")
      cvc5Script <- readUtf8 (dir </> "cvc5.in")
      cvc5Script `shouldBe` z3Script
      readUtf8 (dir </> "cvc5.args") `shouldReturn` "--lang=smt2 --dag-thresh=0 --tlimit=15000\n"

  -- z3's exit status is read (it exits 1 after `unsat`, measured on z3 4.16.0),
  -- but cvc5's exit statuses are unmeasured on the machines this was written on,
  -- so its reply is read as it was before that rule: what it printed is read as
  -- it is, whatever the status, and a failure status with nothing printed is no
  -- answer. Were a real cvc5 to exit with some other status after `unsat`, its
  -- proofs would still be read.
  describe "cvc5's reply, read as before z3's status rule" $ do
    let asSecond reply body = withStubSolvers [("z3", Says "" 139), ("cvc5", reply)] \_ env -> do
          out <- run env [secondHoldsFixture]
          body out

    it "reads an unsat from cvc5 whatever its exit status" $
      asSecond (Says "unsat\n(error \"cannot get value unless after a SAT or UNKNOWN response.\")" 134) \(Output code sout _) -> do
        code `shouldBe` ExitSuccess
        verdictOf 6 sout `shouldBe` "proved"
        unwords (rowFor 6 sout) `shouldSatisfy` ("proved by cvc5 after z3 gave no answer" `isInfixOf`)

    it "reads cvc5's std::bad_alloc as running out of memory, naming that it has no limit" $
      asSecond (SaysOnStderr "terminate called after throwing an instance of 'std::bad_alloc'" 134) \(Output code sout _) -> do
        code `shouldBe` ExitFailure 3
        verdictOf 6 sout `shouldBe` "unknown"
        unwords (rowFor 6 sout) `shouldSatisfy` ("the solver ran out of memory (l4 prove gives it no limit)" `isInfixOf`)
        sout `shouldNotSatisfy` ("DEFECT" `isInfixOf`)

    it "reads a cvc5 that exits 0 and prints nothing as no answer, not as a defect" $
      asSecond (Says "" 0) \(Output code sout _) -> do
        code `shouldBe` ExitFailure 3
        verdictOf 6 sout `shouldBe` "unknown"
        sout `shouldNotSatisfy` ("DEFECT" `isInfixOf`)

  it "reads z3 strictly as the first solver: unsat followed by output it cannot read is a DEFECT" $
    withStubSolvers [("z3", Says "unsat\n(error \"this line is cut off" 0), ("cvc5", unsatReply)] \dir env -> do
      Output code sout _ <- run env [secondHoldsFixture]
      code `shouldBe` ExitFailure 4
      verdictOf 6 sout `shouldBe` "DEFECT"
      unwords (rowFor 6 sout) `shouldSatisfy` ("could not read the solver's output" `isInfixOf`)
      wasAsked dir "cvc5" `shouldReturn` False

  -- Controls: where z3 answers, nothing about the run changes.
  it "without cvc5, says nothing about a second solver when z3 answers every obligation" $
    withStubSolvers [("z3", unsatReply)] \_ env -> do
      Output code sout _ <- run env [secondHoldsFixture]
      code `shouldBe` ExitSuccess
      verdictOf 6 sout `shouldBe` "proved"
      sout `shouldNotSatisfy` ("second solver" `isInfixOf`)
      sout `shouldNotSatisfy` ("cvc5" `isInfixOf`)

  it "does not ask cvc5 when z3 proves the assertion" $
    withStubSolvers [("z3", unsatReply), ("cvc5", cvc5Refutes)] \dir env -> do
      Output code sout _ <- run env [secondHoldsFixture]
      code `shouldBe` ExitSuccess
      rowFor 6 sout `shouldSatisfy` ((== 1) . length)
      sout `shouldNotSatisfy` ("second solver" `isInfixOf`)
      wasAsked dir "cvc5" `shouldReturn` False

  it "does not ask cvc5 when z3 refutes the assertion" $
    withStubSolvers
      [ ("z3", Says "sat\n((|l4_x| (- 1.0))\n (|l4.defined| true)\n (|l4.goal| false))" 0)
      , ("cvc5", unsatReply) ] \dir env -> do
      Output code sout _ <- run env [secondFailsFixture]
      code `shouldBe` ExitFailure 2
      verdictOf 6 sout `shouldBe` "refuted"
      unwords (rowFor 6 sout) `shouldSatisfy` ("counterexample: x = -1" `isInfixOf`)
      unwords (rowFor 6 sout) `shouldNotSatisfy` ("cvc5" `isInfixOf`)
      wasAsked dir "cvc5" `shouldReturn` False

  -- Discovery mirrors z3's: CVC5_EXE first, and a configured path that
  -- does not exist is a hard failure; then cvc5 on PATH.
  it "fails with a named reason when CVC5_EXE names a file that does not exist" $
    withStubSolvers [("z3", unsatReply)] \_ env -> do
      Output code _ serr <- run (("CVC5_EXE", "/nonexistent/cvc5") : env) [secondHoldsFixture]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("CVC5_EXE is set to /nonexistent/cvc5, which does not exist" `isInfixOf`)

  -- CVC5_EXE names the stub's file as installed, `.exe` and all on Windows:
  -- l4 prove takes the variable's path as written.
  it "finds cvc5 through CVC5_EXE" $
    -- named so that a PATH lookup for `cvc5` cannot find it
    withStubSolvers [("z3", unknownReply), ("my-cvc5", unsatReply)] \dir env -> do
      Output code sout _ <- run (("CVC5_EXE", dir </> "bin" </> "my-cvc5" <.> exeExtension) : env) [secondHoldsFixture]
      code `shouldBe` ExitSuccess
      verdictOf 6 sout `shouldBe` "proved"
      sout `shouldSatisfy` ("second solver: stub-my-cvc5 version 0" `isInfixOf`)

  it "prefers CVC5_EXE to a cvc5 on PATH" $
    withStubSolvers [("z3", unknownReply), ("cvc5", unknownReply), ("my-cvc5", unsatReply)] \dir env -> do
      Output code sout _ <- run (("CVC5_EXE", dir </> "bin" </> "my-cvc5" <.> exeExtension) : env) [secondHoldsFixture]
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
      Output code sout _ <- run (("CVC5_EXE", notRunnable) : env) [secondHoldsFixture]
      code `shouldBe` ExitFailure 3
      verdictOf 6 sout `shouldBe` "unknown"
      detailsOf 6 sout `shouldBe` ["the solver said unknown", "the evaluator tried 12 points, and it holds at each"]
      sout `shouldSatisfy` ("second solver: none (could not run " `isInfixOf`)
      sout `shouldSatisfy` ("so 1 question z3 gave no answer to was not retried" `isInfixOf`)

  -- --solver chooses the solvers and their order.
  it "--solver z3 asks z3 alone, as before there was a second solver" $
    withStubSolvers [("z3", unknownReply), ("cvc5", unsatReply)] \dir env -> do
      Output code sout _ <- run env [secondHoldsFixture, "--solver", "z3"]
      code `shouldBe` ExitFailure 3
      verdictOf 6 sout `shouldBe` "unknown"
      detailsOf 6 sout `shouldBe` ["the solver said unknown", "the evaluator tried 12 points, and it holds at each"]
      sout `shouldNotSatisfy` ("second solver" `isInfixOf`)
      wasAsked dir "cvc5" `shouldReturn` False

  it "--solver cvc5 asks cvc5 alone, and needs no z3" $
    withStubSolvers [("cvc5", unsatReply)] \_ env -> do
      Output code sout _ <- run env [secondHoldsFixture, "--solver", "cvc5"]
      code `shouldBe` ExitSuccess
      verdictOf 6 sout `shouldBe` "proved"
      rowFor 6 sout `shouldSatisfy` ((== 1) . length)
      sout `shouldSatisfy` ("solver: stub-cvc5 version 0" `isInfixOf`)

  it "--solver cvc5 --solver z3 asks cvc5 first, and z3 where cvc5 gives no answer" $
    withStubSolvers [("z3", unsatReply), ("cvc5", unknownReply)] \_ env -> do
      Output code sout _ <- run env [secondHoldsFixture, "--solver", "cvc5", "--solver", "z3"]
      code `shouldBe` ExitSuccess
      verdictOf 6 sout `shouldBe` "proved"
      unwords (rowFor 6 sout) `shouldSatisfy` ("proved by z3 after cvc5 gave no answer: the solver said unknown" `isInfixOf`)
      sout `shouldSatisfy` ("second solver: stub-z3 version 0, asked where cvc5 gave no answer: 1 question" `isInfixOf`)

  -- How strictly a reply is read goes by the order the solvers are asked
  -- in, not by which solver it is: the first one's output that cannot be
  -- read is an encoding defect, as z3's always was; a later one's is no
  -- answer.
  it "reads the first solver asked strictly, whichever it is: --solver cvc5 output it cannot read is a DEFECT" $
    withStubSolvers [("cvc5", Says "(error \"Parse Error: <stdin>:2.12: Symbol 'q' not declared as a variable\")" 1)] \_ env -> do
      Output code sout _ <- run env [secondHoldsFixture, "--solver", "cvc5"]
      code `shouldBe` ExitFailure 4
      verdictOf 6 sout `shouldBe` "DEFECT"
      unwords (rowFor 6 sout) `shouldSatisfy` ("unexpected solver output: (error" `isInfixOf`)

  it "--solver cvc5 --solver z3 counts z3 output it cannot read as no answer, z3 being asked second" $
    withStubSolvers [("cvc5", unknownReply), ("z3", Says "(oops" 0)] \_ env -> do
      Output code sout _ <- run env [secondHoldsFixture, "--solver", "cvc5", "--solver", "z3"]
      code `shouldBe` ExitFailure 3
      verdictOf 6 sout `shouldBe` "unknown"
      unwords (rowFor 6 sout) `shouldSatisfy` ("z3, asked next, gave no answer either: could not read its output" `isInfixOf`)

  it "--solver cvc5 with no cvc5 to be found is a named failure, exit 1" $
    withStubSolvers [("z3", unsatReply)] \_ env -> do
      Output code _ serr <- run env [secondHoldsFixture, "--solver", "cvc5"]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("--solver cvc5 was asked for, but no cvc5 was found: set CVC5_EXE or put cvc5 on PATH" `isInfixOf`)

  it "--solver refuses a solver it does not know, naming the two it does" $
    withStubSolvers [("z3", unsatReply)] \_ env -> do
      Output code _ serr <- run env [secondHoldsFixture, "--solver", "yices"]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("the solvers are z3 and cvc5" `isInfixOf`)

  it "--solver refuses a solver named twice" $
    withStubSolvers [("z3", unsatReply)] \_ env -> do
      Output code _ serr <- run env [secondHoldsFixture, "--solver", "z3", "--solver", "z3"]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("--solver z3 is given twice" `isInfixOf`)

  -- With the real solvers. Each is PENDING where cvc5 is not installed, which
  -- includes CI today (pr-checks.yml installs z3 only).
  describe "with the real cvc5" $ do
    it "proves the issue's FLOOR-of-a-product monotonicity claim with cvc5 alone" $ withCvc5 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", floorMonotoneFixture, "--solver", "cvc5", "--timeout", "30"]
      code `shouldBe` ExitSuccess
      verdictOf 18 sout `shouldBe` "proved"
      sout `shouldSatisfy` ("solver: " `isInfixOf`)

    it "proves it by default, cvc5 answering where z3 gives no answer" $ withZ3 $ withCvc5 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", floorMonotoneFixture, "--timeout", "5"]
      code `shouldBe` ExitSuccess
      verdictOf 18 sout `shouldBe` "proved"
      if "proved by cvc5 after z3 gave no answer" `isInfixOf` unwords (rowFor 18 sout)
        then pure ()
        else pendingWith "z3 proved it on its own within 5 s, so the second solver was not exercised"

    it "reads cvc5's own model for a counterexample that is not a whole number" $ withCvc5 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", exactFixture, "--solver", "cvc5"]
      code `shouldBe` ExitFailure 2
      unwords (rowFor 6 sout) `shouldSatisfy` ("counterexample: x = 4 DIVIDED BY 3" `isInfixOf`)
      unwords (rowFor 6 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

    -- cvc5 abbreviates a part repeated in a model value with `let` unless it
    -- is told not to, and the model reader reads only constructors, numbers
    -- and truth values: this counterexample's two fields hold equal records.
    it "reads cvc5's own model for a record whose two fields hold equal values" $ withCvc5 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", twinModelFixture, "--solver", "cvc5"]
      code `shouldBe` ExitFailure 2
      verdictOf 16 sout `shouldBe` "refuted"
      unwords (rowFor 16 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

    it "reads cvc5's own model for a negative counterexample" $ withCvc5 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver-first", secondFailsFixture, "--solver", "cvc5"]
      code `shouldBe` ExitFailure 2
      verdictOf 6 sout `shouldBe` "refuted"
      unwords (rowFor 6 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

    -- The emitted scripts are portable: cvc5 reaches z3's verdicts.
    it "reaches z3's verdicts on the NUMBER and record fixtures" $ withCvc5 $ do
      Output _ numbers _ <- runL4 bin ["prove", "--solver-first", numbersFixture, "--solver", "cvc5"]
      map (`verdictOf` numbers) [12, 15, 18, 22, 25, 28]
        `shouldBe` ["proved", "proved", "proved", "refuted", "refuted", "holds"]
      Output _ records _ <- runL4 bin ["prove", "--solver-first", recordsFixture, "--solver", "cvc5"]
      map (`verdictOf` records) [19, 22] `shouldBe` ["proved", "refuted"]

    -- Every one of these scripts tests for a constructor, which cvc5 1.1.2
    -- reads only when the tester names it bare (measured 2026-12-03).
    it "reaches z3's verdicts on a field read and on spelled choice names" $ withCvc5 $ do
      Output _ fieldRead _ <- runL4 bin ["prove", "--solver-first", fieldReadFixture, "--solver", "cvc5"]
      verdictOf 12 fieldRead `shouldBe` "refuted"
      Output _ names _ <- runL4 bin ["prove", "--solver-first", ctorNamesFixture, "--solver", "cvc5"]
      map (`verdictOf` names) [34, 38] `shouldBe` ["proved", "refuted"]
      unwords (rowFor 38 names) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)
