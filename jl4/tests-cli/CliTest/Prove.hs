-- | Black-box tests for @l4 prove@ (VERIFICATION-BACKEND-LOWERING-SPEC,
-- Phase 1): the verdict per @#ASSERT@, the replayed counterexample, the
-- coverage line, and the exit status a CI job reads.
--
-- The assertions are on VERDICTS and on the values in a counterexample, never
-- on the solver's own text, which differs between z3 versions.
--
-- Every test that needs a solver goes through 'withZ3'. Without one it is
-- reported PENDING (@skipped: z3 not found@), never passed; with
-- @Z3_CHECK_REQUIRED=1@, which the CI Haskell job sets, a missing solver fails
-- the test instead. The @--emit-smt@ tests need no solver at all (R-V6:
-- "goldens over the emitted SMT-LIB2 run with no solver installed").
--
-- The second solver (smucclaw/l4-ide#1098) is tested twice over. Stub solvers,
-- shell scripts this suite writes, decide what each solver answers, so the
-- order of asking, the timeout, the reading of a cvc5 model and the report
-- are pinned on every POSIX machine whatever is installed ('withStubSolvers').
-- The tests that need the real cvc5 go through 'withCvc5', which reports them
-- PENDING when it is absent, as 'withZ3' does for z3.
module CliTest.Prove (spec, fixtures, StubReply (..), stubUnsat, withStubSolvers) where

import Control.Concurrent (threadDelay)
import Control.Exception (onException)
import Control.Monad (forM_, unless, void, when)
import Crypto.Hash (Digest, SHA256, hash)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import Data.Char (isDigit)
import Data.Foldable (fold, toList)
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.List (find, intercalate, isInfixOf, isPrefixOf, isSuffixOf, sort)
import qualified Data.ByteString as BS
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Maybe (fromMaybe)
import Data.Time.Clock (diffUTCTime, getCurrentTime)
import System.Directory
  ( copyFile, createDirectory, createDirectoryIfMissing, createFileLink, doesFileExist, findExecutable
  , getPermissions, listDirectory, makeAbsolute, setOwnerExecutable, setPermissions )
import System.Environment (getEnvironment, lookupEnv)
import System.Exit (ExitCode (..))
import System.FilePath (takeFileName, (</>))
import qualified System.Info as Info
import System.IO.Temp (withSystemTempDirectory)
import System.Process
import Test.Hspec

import L4.Prove.Pin (pinnedZ3)

import CliTest.Common
import CliTest.HangupHeard (withHangupHeard)

numbersFixture, recordsFixture, outOfFragmentFixture, defectFixture, integersFixture, sameLineFixture, assumedFixture,
  collideFixture, localsFixture, decidedFailFixture, exactFixture, hashNameFixture, lazyFieldFixture,
  secondHoldsFixture, roundingFixture, secondFailsFixture, trialFixture, trialLimitFixture, partsFixture, secondPartsFixture, floorMonotoneFixture, secondMixedFixture, twinModelFixture,
  fieldReadFixture, ctorNamesFixture, nestedDeepFixture, noValuesFixture, dupFieldFixture, sameFieldFixture, lazySubjectFixture, lazyEqualsFixture, lazySubpatternFixture, raisesFixture, strictRuleFalseFixture, circularLocalsFixture, roundsFixture, bandsFixture, recursiveTypeFixture, localsChainFixture, localsSharedFixture, wideEqualsFixture, deepEqualsFixture, envUnusedFixture, safetyClausesFixture, refuseExitFixture, evalLimitFixture, evalLimitAfterFixture, localsTrickyFixture, noValueFieldFixture,
  sampleLiteralsFixture, sampleDiagonalFixture, sampleDeepFixture, sampleBigArmFixture, sampleWideFixture,
  sampleEqualInputsFixture, sampleFirstLiteralFixture, sampleManyLiteralsFixture, sampleOptionsFixture, sampleBudgetArmFixture,
  backstopFixture, backstopSixFixture, deepRecordsCostFixture, deepDagCostFixture, choiceOfChoicesCostFixture,
  sampleUpperLiteralFixture, sampleRecordsFixture, sampleRecordsBareFixture, sampleCtorsFixture,
  rebateBuggyFixture, rebateFixedFixture, rebateNoFloorFixture,
  vacuousFixture, jsonFixture, jsonSameNameFixture, premisesReplayFixture, premisesIrrationalFixture,
  datesCalendarFixture, datesRecordsFixture, datesRefusedFixture, datesAddMonthsInputFixture,
  datesS2Fixture, datesS120Fixture, datesCfrFixture, datesOrderFixture, datesWrapFixture, datesIntArithmeticFixture,
  datesDayNumbersFixture, datesDayNumbersEvaluatedFixture, datesDayArithmeticFixture, datesOwnSameFixture, datesOwnEditedFixture,
  datesDayNumbersCoverageFixture, datesOwnAssumedFixture, datesOwnBracketsFixture, datesOwnAnnoBracketFixture, datesOwnWordedFixture, datesOwnSpacedFixture,
  datesCaptureFixture, datesCaptureFaithfulFixture, datesCaptureMonthsFixture, datesCaptureMonthsFaithfulFixture, datesLibPathFixture,
  datesBigMonthFixture, datesMonthBelowOneFixture, refuseImportedFixture, refuseInFileFixture, datesOwnDmyFixture, datesOwnThreeFixture,
  refusePositionsFixture, refuseSortsFixture, refuseNumbersFixture, refuseCoverageFixture, refuseNoSortFixture,
  maybeFixture, maybeCoverageFixture, maybeSamplesFixture, parametricFixture, parametricCoverageFixture, parametricSamplesFixture,
  polymorphicFixture, polymorphicCoverageFixture, parametricRefusedFixture,
  refuseFieldsFixture, recordReadWholeFixture, refuseLocalSortFixture, refuseLocalChainFixture, parametricLoopFixture, placeholderDeep22Fixture, placeholderDeep30Fixture,
  datesCoverageFromSerialFixture, datesCoverageSerialFixture, datesCatalaGateFixture, datesCatalaGateSerialFixture, datesCatalaGateOrderFixture, datesManyCallsFixture, expectedOrderScript :: FilePath
premisesReplayFixture = fixtureDir </> "prove" </> "premises-replay.l4"
datesCalendarFixture = fixtureDir </> "prove" </> "dates-calendar.l4"
datesRecordsFixture  = fixtureDir </> "prove" </> "dates-records.l4"
datesRefusedFixture  = fixtureDir </> "prove" </> "dates-refused.l4"
datesAddMonthsInputFixture = fixtureDir </> "prove" </> "dates-add-months-input.l4"
datesS2Fixture       = fixtureDir </> "prove" </> "dates-s2.l4"
datesS120Fixture     = fixtureDir </> "prove" </> "dates-s120.l4"
datesCfrFixture      = fixtureDir </> "prove" </> "dates-cfr.l4"
datesOrderFixture    = fixtureDir </> "prove" </> "dates-order.l4"
datesWrapFixture     = fixtureDir </> "prove" </> "dates-wrap.l4"
datesIntArithmeticFixture = fixtureDir </> "prove" </> "dates-int-arithmetic.l4"
datesDayNumbersFixture = fixtureDir </> "prove" </> "dates-day-numbers.l4"
datesDayNumbersEvaluatedFixture = fixtureDir </> "prove" </> "dates-day-numbers-evaluated.l4"
datesDayArithmeticFixture = fixtureDir </> "prove" </> "dates-day-arithmetic.l4"
datesOwnSameFixture = fixtureDir </> "prove" </> "dates-own-daydate" </> "same.l4"
datesOwnEditedFixture = fixtureDir </> "prove" </> "dates-own-daydate" </> "edited.l4"
datesDayNumbersCoverageFixture = fixtureDir </> "prove" </> "dates-day-numbers-coverage.l4"
datesOwnAssumedFixture = fixtureDir </> "prove" </> "dates-own-daydate" </> "assumed.l4"
datesOwnBracketsFixture = fixtureDir </> "prove" </> "dates-own-daydate" </> "brackets.l4"
datesOwnAnnoBracketFixture = fixtureDir </> "prove" </> "dates-own-daydate" </> "annobracket.l4"
datesCaptureFixture = fixtureDir </> "prove" </> "dates-own-daydate" </> "capture.l4"
datesCaptureFaithfulFixture = fixtureDir </> "prove" </> "dates-own-daydate" </> "capturefaithful.l4"
datesCaptureMonthsFixture = fixtureDir </> "prove" </> "dates-own-daydate" </> "capturemonths.l4"
datesCaptureMonthsFaithfulFixture = fixtureDir </> "prove" </> "dates-own-daydate" </> "capturemonthsfaithful.l4"
datesLibPathFixture = fixtureDir </> "prove" </> "dates-own-daydate" </> "libpath.l4"
datesOwnWordedFixture = fixtureDir </> "prove" </> "dates-own-daydate" </> "worded.l4"
datesOwnSpacedFixture = fixtureDir </> "prove" </> "dates-own-daydate" </> "spaced.l4"
datesBigMonthFixture = fixtureDir </> "prove" </> "dates-big-month.l4"
datesMonthBelowOneFixture = fixtureDir </> "prove" </> "dates-month-below-one.l4"
datesOwnDmyFixture = fixtureDir </> "prove" </> "dates-own-daydate" </> "dmy.l4"
datesOwnThreeFixture = fixtureDir </> "prove" </> "dates-own-daydate" </> "own3.l4"
datesCoverageFromSerialFixture = fixtureDir </> "prove" </> "dates-coverage-from-serial.l4"
datesCoverageSerialFixture = fixtureDir </> "prove" </> "dates-coverage-serial.l4"
datesCatalaGateFixture = fixtureDir </> "prove" </> "dates-catala-gate.l4"
datesCatalaGateSerialFixture = fixtureDir </> "prove" </> "dates-catala-gate-serial.l4"
datesCatalaGateOrderFixture = fixtureDir </> "prove" </> "dates-catala-gate-order.l4"
datesManyCallsFixture = fixtureDir </> "prove" </> "dates-many-calls.l4"
expectedOrderScript = fixtureDir </> "prove" </> "expected-scripts" </> "dates-order-14-1.smt2"
refuseImportedFixture = fixtureDir </> "prove" </> "refuse-imported" </> "main.l4"
refuseInFileFixture = fixtureDir </> "prove" </> "refuse-in-file.l4"
refusePositionsFixture = fixtureDir </> "prove" </> "refuse-positions.l4"
refuseSortsFixture = fixtureDir </> "prove" </> "refuse-sorts.l4"
refuseNumbersFixture = fixtureDir </> "prove" </> "refuse-imported" </> "numbers.l4"
refuseCoverageFixture = fixtureDir </> "prove" </> "refuse-coverage.l4"
refuseNoSortFixture = fixtureDir </> "prove" </> "refuse-no-sort.l4"
maybeFixture = fixtureDir </> "prove" </> "maybe.l4"
maybeCoverageFixture = fixtureDir </> "prove" </> "maybe-coverage.l4"
maybeSamplesFixture = fixtureDir </> "prove" </> "maybe-samples.l4"
parametricFixture = fixtureDir </> "prove" </> "parametric.l4"
parametricCoverageFixture = fixtureDir </> "prove" </> "parametric-coverage.l4"
parametricSamplesFixture = fixtureDir </> "prove" </> "parametric-samples.l4"
polymorphicFixture = fixtureDir </> "prove" </> "polymorphic.l4"
polymorphicCoverageFixture = fixtureDir </> "prove" </> "polymorphic-coverage.l4"
parametricRefusedFixture = fixtureDir </> "prove" </> "parametric-refused.l4"
refuseFieldsFixture = fixtureDir </> "prove" </> "refuse-fields.l4"
recordReadWholeFixture = fixtureDir </> "prove" </> "record-read-whole.l4"
refuseLocalSortFixture = fixtureDir </> "prove" </> "refuse-local-sort.l4"
refuseLocalChainFixture = fixtureDir </> "prove" </> "refuse-local-chain.l4"
parametricLoopFixture = fixtureDir </> "prove" </> "parametric-loop.l4"
placeholderDeep22Fixture = fixtureDir </> "prove" </> "placeholder-deep22.l4"
placeholderDeep30Fixture = fixtureDir </> "prove" </> "placeholder-deep30.l4"
premisesIrrationalFixture = fixtureDir </> "prove" </> "premises-irrational.l4"
jsonSameNameFixture  = fixtureDir </> "prove" </> "json-same-name.l4"
vacuousFixture       = fixtureDir </> "prove" </> "vacuous.l4"
jsonFixture          = fixtureDir </> "prove" </> "json.l4"
numbersFixture       = fixtureDir </> "prove" </> "numbers.l4"
recordsFixture       = fixtureDir </> "prove" </> "records.l4"
outOfFragmentFixture = fixtureDir </> "prove" </> "out-of-fragment.l4"
defectFixture        = fixtureDir </> "prove" </> "defect.l4"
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
roundingFixture      = fixtureDir </> "prove" </> "rounding.l4"
secondFailsFixture   = fixtureDir </> "prove" </> "second-fails.l4"
trialFixture         = fixtureDir </> "prove" </> "trial.l4"
trialLimitFixture    = fixtureDir </> "prove" </> "trial-limit.l4"
partsFixture         = fixtureDir </> "prove" </> "parts.l4"
secondPartsFixture   = fixtureDir </> "prove" </> "parts-half.l4"
floorMonotoneFixture = fixtureDir </> "prove" </> "floor-monotone.l4"
secondMixedFixture   = fixtureDir </> "prove" </> "second-mixed.l4"
twinModelFixture     = fixtureDir </> "prove" </> "twin-model.l4"
fieldReadFixture     = fixtureDir </> "prove" </> "field-read.l4"
ctorNamesFixture     = fixtureDir </> "prove" </> "ctor-names.l4"
nestedDeepFixture    = fixtureDir </> "prove" </> "nested-deep.l4"
noValuesFixture      = fixtureDir </> "prove" </> "no-values.l4"
dupFieldFixture      = fixtureDir </> "prove" </> "dup-field.l4"
sameFieldFixture     = fixtureDir </> "prove" </> "same-field" </> "main.l4"
lazySubjectFixture   = fixtureDir </> "prove" </> "lazy-subject.l4"
lazyEqualsFixture    = fixtureDir </> "prove" </> "lazy-equals.l4"
lazySubpatternFixture = fixtureDir </> "prove" </> "lazy-subpattern.l4"
raisesFixture        = fixtureDir </> "prove" </> "raises.l4"
strictRuleFalseFixture = fixtureDir </> "prove" </> "strict-rule-false.l4"
circularLocalsFixture = fixtureDir </> "prove" </> "circular-locals.l4"
roundsFixture        = fixtureDir </> "prove" </> "rounds.l4"
bandsFixture         = fixtureDir </> "prove" </> "bands.l4"
recursiveTypeFixture = fixtureDir </> "prove" </> "recursive-type.l4"
localsChainFixture   = fixtureDir </> "prove" </> "locals-chain.l4"
localsSharedFixture  = fixtureDir </> "prove" </> "locals-shared.l4"
wideEqualsFixture    = fixtureDir </> "prove" </> "wide-equals.l4"
deepEqualsFixture    = fixtureDir </> "prove" </> "deep-equals.l4"
envUnusedFixture     = fixtureDir </> "prove" </> "env-unused.l4"
safetyClausesFixture = fixtureDir </> "prove" </> "safety-clauses.l4"
refuseExitFixture    = fixtureDir </> "prove" </> "refuse-exit.l4"
evalLimitFixture     = fixtureDir </> "prove" </> "eval-limit.l4"
evalLimitAfterFixture = fixtureDir </> "prove" </> "eval-limit-after.l4"
localsTrickyFixture  = fixtureDir </> "prove" </> "locals-tricky.l4"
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
backstopFixture = fixtureDir </> "prove" </> "backstop-consider.l4"
backstopSixFixture = fixtureDir </> "prove" </> "backstop-consider-six.l4"
deepRecordsCostFixture = fixtureDir </> "prove" </> "deep-records-cost.l4"
deepDagCostFixture = fixtureDir </> "prove" </> "deep-dag-cost.l4"
choiceOfChoicesCostFixture = fixtureDir </> "prove" </> "choice-of-choices-cost.l4"
rebateBuggyFixture   = fixtureDir </> "prove" </> "rates-rebate-buggy.l4"
rebateFixedFixture   = fixtureDir </> "prove" </> "rates-rebate-fixed.l4"
rebateNoFloorFixture = fixtureDir </> "prove" </> "rates-rebate-no-floor.l4"

z3OldFixture :: FilePath
z3OldFixture = fixtureDir </> "prove" </> "z3-old.l4"

fixtures :: [FilePath]
fixtures = [numbersFixture, recordsFixture, outOfFragmentFixture, defectFixture, integersFixture, sameLineFixture, assumedFixture
           , collideFixture, localsFixture, decidedFailFixture, exactFixture, hashNameFixture, lazyFieldFixture
           , secondHoldsFixture, secondFailsFixture, trialFixture, trialLimitFixture, partsFixture, secondPartsFixture, floorMonotoneFixture, secondMixedFixture, twinModelFixture
           , fieldReadFixture, ctorNamesFixture, nestedDeepFixture, noValuesFixture, dupFieldFixture, sameFieldFixture, lazySubjectFixture, lazyEqualsFixture, lazySubpatternFixture, raisesFixture, strictRuleFalseFixture, circularLocalsFixture
           , roundsFixture, bandsFixture, recursiveTypeFixture, localsChainFixture, localsSharedFixture, wideEqualsFixture, deepEqualsFixture, envUnusedFixture, safetyClausesFixture, refuseExitFixture, evalLimitFixture, evalLimitAfterFixture, localsTrickyFixture, noValueFieldFixture
           , sampleLiteralsFixture, sampleDiagonalFixture, sampleDeepFixture, sampleBigArmFixture, sampleWideFixture
           , sampleEqualInputsFixture, sampleFirstLiteralFixture, sampleManyLiteralsFixture, sampleOptionsFixture, sampleBudgetArmFixture
           , sampleUpperLiteralFixture, sampleRecordsFixture, sampleRecordsBareFixture, sampleCtorsFixture
           , backstopFixture, backstopSixFixture, deepRecordsCostFixture, deepDagCostFixture, choiceOfChoicesCostFixture
           , vacuousFixture, jsonFixture, jsonSameNameFixture, premisesReplayFixture, premisesIrrationalFixture
           , datesCalendarFixture, datesRecordsFixture, datesRefusedFixture, datesAddMonthsInputFixture
           , datesS2Fixture, datesS120Fixture, datesCfrFixture, datesOrderFixture, datesWrapFixture, datesIntArithmeticFixture
           , datesDayNumbersFixture, datesDayNumbersEvaluatedFixture, datesDayArithmeticFixture, datesOwnSameFixture, datesOwnEditedFixture, datesDayNumbersCoverageFixture, datesOwnAssumedFixture
           , datesOwnBracketsFixture, datesOwnAnnoBracketFixture, datesCaptureFixture, datesCaptureFaithfulFixture, datesCaptureMonthsFixture, datesCaptureMonthsFaithfulFixture, datesLibPathFixture
           , fixtureDir </> "prove" </> "dates-own-daydate" </> "owncapture.l4", fixtureDir </> "prove" </> "dates-own-daydate" </> "owncapturefaithful.l4"
           , fixtureDir </> "prove" </> "dates-own-daydate" </> "owncapturemonths.l4", fixtureDir </> "prove" </> "dates-own-daydate" </> "owncapturemonthsfaithful.l4"
           , datesOwnWordedFixture, datesOwnSpacedFixture, datesBigMonthFixture, datesMonthBelowOneFixture, refuseImportedFixture, refuseInFileFixture, datesOwnDmyFixture, datesOwnThreeFixture
           , datesCoverageFromSerialFixture, datesCoverageSerialFixture, datesCatalaGateFixture, datesCatalaGateSerialFixture, datesCatalaGateOrderFixture, datesManyCallsFixture, expectedOrderScript
           , fixtureDir </> "prove" </> "dates-own-daydate" </> "owndmy.l4"
           , fixtureDir </> "prove" </> "dates-own-daydate" </> "ownannobracket.l4"
           , fixtureDir </> "prove" </> "refuse-imported" </> "reflib.l4"
           , refusePositionsFixture, refuseSortsFixture, refuseNumbersFixture, refuseCoverageFixture, refuseNoSortFixture
           , maybeFixture, maybeCoverageFixture, maybeSamplesFixture, parametricFixture, parametricCoverageFixture, parametricSamplesFixture
           , polymorphicFixture, polymorphicCoverageFixture, parametricRefusedFixture
           , refuseFieldsFixture, recordReadWholeFixture, refuseLocalSortFixture, refuseLocalChainFixture, parametricLoopFixture, placeholderDeep22Fixture, placeholderDeep30Fixture
           , fixtureDir </> "prove" </> "refuse-imported" </> "reflibn.l4"
           , fixtureDir </> "prove" </> "dates-own-daydate" </> "owndays.l4", fixtureDir </> "prove" </> "dates-own-daydate" </> "ownedited.l4"
           , fixtureDir </> "prove" </> "dates-own-daydate" </> "ownassumed.l4"
           , fixtureDir </> "prove" </> "dates-own-daydate" </> "ownbrackets.l4", fixtureDir </> "prove" </> "dates-own-daydate" </> "ownworded.l4"
           , fixtureDir </> "prove" </> "dates-own-daydate" </> "ownspaced.l4"
           , fixtureDir </> "date-from-dmy-wrap.l4"
           , fixtureDir </> "prove" </> "same-field" </> "one.l4", fixtureDir </> "prove" </> "same-field" </> "two.l4"
           , rebateBuggyFixture, rebateFixedFixture, rebateNoFloorFixture, z3OldFixture]

-- | The lines of a run's report that belong to the @#ASSERT@ on this line of
-- the fixture: its verdict line, and the indented lines under it.
rowFor :: Int -> String -> [String]
rowFor n sout =
  case break isRow (lines sout) of
    (_, r : rest) -> r : takeWhile ("      " `isPrefixOf`) rest
    _ -> []
 where
  isRow l = (":" <> show n <> ":") `isInfixOf` l && "#ASSERT" `isInfixOf` l

verdictOf :: Int -> String -> String
verdictOf n sout = case rowFor n sout of
  (r : _) -> takeWhile (/= ' ') (dropWhile (== ' ') r)
  [] -> "<no row for line " <> show n <> ">"

-- | The distinct strings of a list.
nubString :: [String] -> [String]
nubString = foldr (\x acc -> x : filter (/= x) acc) []

-- | The text after the first occurrence of a phrase in a line of the report, up to
-- the next " the evaluator": the value a counterexample prints.
valueAfter :: String -> String -> String
valueAfter phrase = go
 where
  go [] = ""
  go str@(_ : rest)
    | phrase `isPrefixOf` str = upToEvaluator (drop (length phrase) str)
    | otherwise = go rest
  upToEvaluator str
    | " the evaluator" `isPrefixOf` str = ""
    | otherwise = case str of
        [] -> ""
        c : cs -> c : upToEvaluator cs

-- | The records of a @--json@ run, one a line; a line that is not a JSON
-- value is left out, so a test compares the count with 'outputLines'.
jsonRecords :: String -> [Aeson.Value]
jsonRecords sout = [ v | l <- outputLines sout, Just v <- [Aeson.decodeStrict (TE.encodeUtf8 (T.pack l))] ]

-- | The lines of a run's output, without the @\r@ Windows ends them with.
outputLines :: String -> [String]
outputLines = map (filter (/= '\r')) . lines

-- | The record of the @#ASSERT@ on this line of the fixture.
recordAt :: Int -> [Aeson.Value] -> Aeson.Value
recordAt n rs = fromMaybe Aeson.Null (find (\r -> jsonAt ["line"] r == Aeson.Number (fromIntegral n)) rs)

-- | The value at a path of keys, 'Aeson.Null' where there is none.
jsonAt :: [String] -> Aeson.Value -> Aeson.Value
jsonAt [] v = v
jsonAt (k : ks) (Aeson.Object o) = maybe Aeson.Null (jsonAt ks) (KeyMap.lookup (Key.fromString k) o)
jsonAt _ _ = Aeson.Null

-- | A SHA-256 written as @--json@ writes it: 64 lower-case hexadecimal digits.
isSha256 :: Aeson.Value -> Bool
isSha256 = \case
  Aeson.String t -> T.length t == 64 && T.all (\c -> isDigit c || c `elem` ("abcdef" :: String)) t
  _ -> False

-- | An exact fraction as @--json@ writes a number.
fraction :: Integer -> Integer -> Aeson.Value
fraction n d = Aeson.object [(Key.fromString "num", Aeson.toJSON n), (Key.fromString "den", Aeson.toJSON d)]

-- | The value a counterexample gives to a name, read from the row's
-- @counterexample:@ line up to the comma that ends it or the end of the line:
-- @x = 0.5@ gives @0.5@, and @x = 4 DIVIDED BY 3@ gives @4 DIVIDED BY 3@.
valueOf :: String -> [String] -> Maybe String
valueOf name row = case filter ("counterexample:" `isInfixOf`) row of
  (l : _) -> go (words l)
  [] -> Nothing
 where
  go (n : "=" : rest) | n == name = Just (unwords (upToComma rest))
  go (_ : rest) = go rest
  go [] = Nothing
  upToComma (t : ts) = case reverse t of
    ',' : r -> [reverse r]
    _ -> t : upToComma ts
  upToComma [] = []

-- | A value that is not a whole number: one printed with a decimal point, or
-- as a division, which is how @l4 prove@ prints a number with no short
-- decimal form (@4 DIVIDED BY 3@).
isFraction :: String -> Bool
isFraction v = '.' `elem` v || "DIVIDED BY" `isInfixOf` v

----------------------------------------------------------------------------
-- Stub solvers, and the real cvc5
----------------------------------------------------------------------------

-- | What a stub solver does with a script.
data StubReply
  = Says String Int  -- ^ print this, then exit with this status
  | SaysOnStderr String Int -- ^ print this on standard error and nothing on standard output
  | SaysBoth String String Int -- ^ print the first on standard output, the second on standard error, and exit with this status
  | Refusing [String] StubReply -- ^ this reply, from a program that stops at each of these flags, saying that it does not know it
  | HandsTo FilePath -- ^ give the script to this solver, and print what it prints
  | Hangs            -- ^ never answer, so that the driver's --timeout fires
  | Versioned String StubReply -- ^ this reply, from a program that answers @--version@ with this text
  | HangsWith Bool   -- ^ never answer, and leave the work to a program of its own; both their process ids are a line of @DIR/NAME.pids@. Do the two take no notice of a request to stop?
  | ByPosition [(String, StubReply)] StubReply
    -- ^ the reply paired with the first text the script contains, else the
    -- last; a script's first line names its #ASSERT's position, so
    -- @"f.l4:7:"@ picks the obligation on line 7

-- | What cvc5 and z3 print for `unsat`: the answer, and then the error a solver
-- gives for the script's closing get-value (on standard output, exit status 0).
stubUnsat :: StubReply
stubUnsat = Says "unsat\n(error \"cannot get value unless after a SAT or UNKNOWN response.\")" 0

-- | Run the body with stub solvers on a @PATH@ of their own.
--
-- Each stub is a POSIX shell script named for the solver it stands in for. It
-- answers @--version@ with @stub-NAME version 0@, adding a line to
-- @DIR/NAME.version@ each time; asked anything else, it keeps the script it
-- was given in @DIR/NAME.in@ (its standard input, or the file its last
-- argument names), adds it to @DIR/NAME.all@, and keeps its arguments in
-- @DIR/NAME.args@, then replies. So @DIR/NAME.in@ exists exactly when that
-- solver was asked about an obligation, and @DIR/NAME.version@ exactly when
-- it was started at all.
--
-- The body gets DIR and the child's environment, in which @PATH@ is the stubs'
-- directory ALONE and @Z3_EXE@, @CVC5_EXE@, @AXEYUM_EXE@ and @Z3_MEMORY_MB@ are unset: no solver installed
-- on this machine can answer in a stub's place. So a stub runs @cat@ and
-- @sleep@, the only tools it needs, by absolute path: the one each has on this
-- test process's own @PATH@ when the stub is written (NixOS has no @/bin/cat@),
-- or @/bin/cat@ and @/bin/sleep@ where that @PATH@ has none.
withStubSolvers :: [(String, StubReply)] -> (FilePath -> [(String, String)] -> IO ()) -> IO ()
withStubSolvers stubs body
  | Info.os == "mingw32" = pendingWith "the stub solvers are POSIX shell scripts"
  | otherwise = withSystemTempDirectory "l4-prove-stubs" \dir -> do
      let stubBin = dir </> "bin"
      createDirectory stubBin
      forM_ stubs \(name, reply) -> writeStub dir (stubBin </> name) name reply
      parent <- getEnvironment
      body dir (("PATH", stubBin) : [ kv | kv@(k, _) <- parent, k `notElem` ["PATH", "Z3_EXE", "CVC5_EXE", "AXEYUM_EXE", "Z3_MEMORY_MB"] ])

writeStub :: FilePath -> FilePath -> String -> StubReply -> IO ()
writeStub dir path name reply = do
  cat <- hostTool "cat"
  sleep <- hostTool "sleep"
  let record ext = "'" <> (dir </> name) <> ext <> "'"
      refused = case reply of
        Refusing flags _ -> flags
        _ -> []
      replyLines = \case
        Says out code -> [cat <> " <<'L4_STUB_END'", out, "L4_STUB_END", "exit " <> show code]
        SaysOnStderr err code -> [cat <> " >&2 <<'L4_STUB_END'", err, "L4_STUB_END", "exit " <> show code]
        SaysBoth out err code ->
          [cat <> " <<'L4_STUB_END'", out, "L4_STUB_END", cat <> " >&2 <<'L4_STUB_END'", err, "L4_STUB_END", "exit " <> show code]
        Refusing _ r -> replyLines r
        Versioned _ r -> replyLines r
        HandsTo solver -> ["exec '" <> solver <> "' -in -T:20 < " <> record ".in"]
        Hangs -> ["exec " <> sleep <> " 60"]
        HangsWith stubborn -> [ "trap '' TERM HUP INT" | stubborn ] <>
          [ sleep <> " 90 &"
          , "echo $$ $! >> " <> record ".pids", "wait" ]
        ByPosition cases fallback ->
          ["case \"$script\" in"]
          <> concat [ ("  *'" <> pat <> "'*)") : replyLines r <> ["  ;;"] | (pat, r) <- cases ]
          <> ["  *)"] <> replyLines fallback <> ["  ;;", "esac"]
      version = case reply of
        Versioned said _ -> said
        _ -> "stub-" <> name <> " version 0"
  writeFile path $ unlines $
    [ "#!/bin/sh"
    , "case \" $* \" in" ]
    <> [ "  *\" " <> flag <> " \"*) echo 'unknown flag " <> flag <> "' >&2; exit 2;;" | flag <- refused ] <>
    [ "  *' --version '*) echo started >> " <> record ".version" <> "; echo '" <> version <> "'; exit 0;;"
    , "esac"
    , "printf '%s\\n' \"$*\" > " <> record ".args"
    , "last=; for a in \"$@\"; do last=$a; done"
    , "if [ -n \"$last\" ] && [ -f \"$last\" ]; then " <> cat <> " \"$last\" > " <> record ".in"
        <> "; else " <> cat <> " > " <> record ".in" <> "; fi"
    , cat <> " " <> record ".in" <> " >> " <> record ".all"
    , "script=$(" <> cat <> " " <> record ".in" <> ")"
    ]
    <> replyLines reply
  p <- getPermissions path
  setPermissions path (setOwnerExecutable True p)

-- | The absolute path of a tool a stub runs, quoted for the shell: where it is
-- on this test process's @PATH@ (made absolute, since a @PATH@ entry may be
-- relative), or under @/bin@ where it is not found.
hostTool :: String -> IO String
hostTool tool = do
  found <- traverse makeAbsolute =<< findExecutable tool
  pure ("'" <> fromMaybe ("/bin/" <> tool) found <> "'")

-- | Was this stub asked about an obligation?
wasAsked :: FilePath -> String -> IO Bool
wasAsked dir name = doesFileExist (dir </> name <> ".in")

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

-- | 'runL4', failing the example if it takes more than a minute: a question
-- that grows with each local definition does not finish, and a test that
-- waited for it would hold up the suite instead of failing.
runL4InAMinute :: FilePath -> [String] -> IO Output
runL4InAMinute bin args = do
  r <- runL4Within 60 bin args
  case r of
    Just out -> pure out
    Nothing -> expectationFailure "l4 prove took more than a minute" >> fail "l4 prove took more than a minute"

spec :: FilePath -> Spec
spec bin = describe "l4 prove" $ do
  -- An old z3 can run out of time on what a newer one proves at once
  -- (rounding.l4: z3 4.8.12 gave no answer in 120 s where z3 4.16.0 proved it
  -- in a tenth of a second), and the version printed at the foot
  -- of the report does not say so.
  describe "says once that an old z3 may be why claims timed out" do
    let run version reply extra = do
          result <- newIORef (ExitSuccess, "")
          withStubSolvers [("z3", Versioned ("Z3 version " <> version <> " - 64 bit") reply)] \_ env -> do
            Output code sout _ <- runL4WithEnv (Just env) bin (["prove", z3OldFixture, "--solver", "z3", "--timeout", "1"] <> extra)
            writeIORef result (code, sout)
          readIORef result
        noted = filter ("may settle what this one ran out of time on" `isInfixOf`) . map (filter (/= '\r')) . lines
        pinned = intercalate "." (map show (fold pinnedZ3))
        -- a stub is a shell script, which 'withStubSolvers' skips on Windows
        posix act = if Info.os == "mingw32" then pendingWith "the stub solvers are POSIX shell scripts" else act

    it "after the solver line, once for two claims that time out" $ posix do
      (code, sout) <- run "4.8.12" Hangs []
      code `shouldBe` ExitFailure 3
      length (filter ("timeout after 1s" `isInfixOf`) (lines sout)) `shouldBe` 2
      noted sout `shouldBe` [ "z3 4.8.12 is older than " <> pinned <> ", the version l4 is tested with; a newer z3 may settle what this one ran out of time on" ]
      dropWhile (not . ("solver: " `isPrefixOf`)) (map (filter (/= '\r')) (lines sout)) `shouldBe` ("solver: Z3 version 4.8.12 - 64 bit" : noted sout)

    it "says nothing where no claim timed out" $ posix do
      (code, sout) <- run "4.8.12" (Says "unknown" 0) []
      code `shouldBe` ExitFailure 3
      noted sout `shouldBe` []

    it "says nothing of a z3 at or above the pinned version, or of a version it cannot read" $ posix do
      forM_ [pinned, "999.0.0", "4.8.x"] \version -> do
        (code, sout) <- run version Hangs []
        code `shouldBe` ExitFailure 3
        noted sout `shouldBe` []

    it "leaves --json and the exit status as they are" $ posix do
      old <- run "4.8.12" Hangs ["--json"]
      new <- run pinned Hangs ["--json"]
      fst old `shouldBe` ExitFailure 3
      old `shouldBe` new

  it "refutes both polarities of the smallest undecidable assertion, with the witness the spec predicts (R-V3)" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", assumedFixture]
    code `shouldBe` ExitFailure 2
    verdictOf 7 sout `shouldBe` "refuted"
    verdictOf 8 sout `shouldBe` "refuted"
    unwords (rowFor 7 sout) `shouldSatisfy` ("counterexample: b = FALSE" `isInfixOf`)
    unwords (rowFor 8 sout) `shouldSatisfy` ("counterexample: b = TRUE" `isInfixOf`)
    -- R-V5: a counterexample is reported only once the evaluator agrees
    unwords (rowFor 7 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

  it "proves, refutes and leaves to the evaluator the right #ASSERTs over NUMBER" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", numbersFixture]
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
    verdictOf 28 sout `shouldBe` "decided"
    sout `shouldSatisfy` ("coverage: 6 #ASSERT: 1 decided by evaluation, not re-proved; 5 obligations: 3 proved, 2 refuted, 0 unknown" `isInfixOf`)
    sout `shouldSatisfy` ("solver: " `isInfixOf`)

  it "unfolds a CONSIDER over an enumeration and reads a record's fields" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", recordsFixture]
    code `shouldBe` ExitFailure 2
    verdictOf 19 sout `shouldBe` "proved"
    verdictOf 22 sout `shouldBe` "refuted"
    unwords (rowFor 22 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

  it "reports what it cannot lower as unknown, naming the reason, and exits 3" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", outOfFragmentFixture]
    code `shouldBe` ExitFailure 3
    verdictOf 6 sout `shouldBe` "unknown"
    unwords (rowFor 6 sout) `shouldSatisfy` ("out of fragment: STRING" `isInfixOf`)

  -- The positive control for R-V5's sat half: the encoding is known to be
  -- wrong at p = 0 (a record passed to another rule is lowered as if every
  -- field were read), and the replay must say so instead of reporting a
  -- counterexample.
  it "reports a model the evaluator rejects as an ENCODING DEFECT, never as refuted, and exits 4" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", defectFixture]
    code `shouldBe` ExitFailure 4
    verdictOf 17 sout `shouldBe` "ENCODING"
    unwords (rowFor 17 sout) `shouldSatisfy` ("counted the assertion as undefined at p = 0, but the evaluator says it holds there" `isInfixOf`)

  -- Soundness: a guard such as ISINTEGER is a hypothesis of its own
  -- obligation and never changes a NUMBER's sort, or the unguarded assertion
  -- below would be "proved" over the integers.
  it "keeps a NUMBER Real whatever guard an assertion carries" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", integersFixture]
    code `shouldBe` ExitFailure 2
    verdictOf 7 sout `shouldBe` "refuted"
    unwords (rowFor 7 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)
    verdictOf 10 sout `shouldBe` "proved"

  -- The guards a drafter has for "whole" or "bounded" are hypotheses of the
  -- one obligation they sit in. A refutation at a fraction must survive
  -- outside the guard (lines 7 and 19) and inside a bound that does not imply
  -- wholeness (line 25); the guarded twins are proved (lines 10, 16, 22).
  it "admits an ISINTEGER, FLOOR or bound guard only as a hypothesis, so a fraction still refutes" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", integersFixture]
    code `shouldBe` ExitFailure 2
    forM_ [10, 16, 22] \n -> verdictOf n sout `shouldBe` "proved"
    forM_ [7, 19, 25] \n -> do
      verdictOf n sout `shouldBe` "refuted"
      unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)
      fmap isFraction (valueOf "x" (rowFor n sout)) `shouldBe` Just True
    sout `shouldSatisfy` ("coverage: 6 #ASSERT: 0 decided by evaluation, not re-proved; 6 obligations: 3 proved, 3 refuted, 0 unknown" `isInfixOf`)

  -- The same property, stated where no solver is needed: no declaration is an
  -- Int, and the ISINTEGER guard is the antecedent of the goal.
  it "declares every NUMBER Real in the emitted SMT-LIB2, with a guard as the antecedent of the goal" $
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      Output code _ _ <- runL4 bin ["prove", integersFixture, "--emit-smt", dir]
      code `shouldBe` ExitSuccess
      files <- sort <$> listDirectory dir
      -- one script for each obligation, and beside it, where the assertion
      -- has premises, a script that asks whether the premises can hold
      length (filter (not . ("-premises.smt2" `isSuffixOf`)) files) `shouldBe` 6
      forM_ files \f -> do
        script <- readFile (dir </> f)
        script `shouldSatisfy` ("(declare-const |l4_x| Real)" `isInfixOf`)
        filter ("(declare" `isPrefixOf`) (lines script) `shouldSatisfy` all (not . ("Int" `isInfixOf`))
      guarded <- readFile (dir </> "integers-10-1.smt2")
      guarded `shouldSatisfy` ("(=> (is_int |l4_x|)" `isInfixOf`)

  -- The New Zealand rates rebate (the deck "20190514 Multilateral Isomorphism
  -- in L4"): the buggy form takes a bare MINUS for the income excess.
  it "finds the rates-rebate bug: the rebate over its ceiling is refuted, with a counterexample the evaluator replays" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", rebateBuggyFixture]
    -- 2, not 4: the replay agrees, so no ENCODING DEFECT
    code `shouldBe` ExitFailure 2
    -- the deck's worked number, decided by the evaluator and not the solver
    verdictOf 63 sout `shouldBe` "decided"
    unwords (rowFor 63 sout) `shouldSatisfy` ("assertion satisfied" `isInfixOf`)
    verdictOf 67 sout `shouldBe` "decided"
    forM_ [77, 81] \n -> do
      verdictOf n sout `shouldBe` "refuted"
      unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)
    sout `shouldSatisfy` ("coverage: 4 #ASSERT: 2 decided by evaluation, not re-proved; 2 obligations: 0 proved, 2 refuted, 0 unknown" `isInfixOf`)

  it "proves the same assertions on the clamped rates-rebate rule, monotonicity in income among them" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", rebateFixedFixture]
    code `shouldBe` ExitSuccess
    -- the deck's worked number again: 560 where the buggy form pays 630
    verdictOf 74 sout `shouldBe` "decided"
    unwords (rowFor 74 sout) `shouldSatisfy` ("assertion satisfied" `isInfixOf`)
    forM_ [89, 93, 99] \n -> verdictOf n sout `shouldBe` "proved"
    sout `shouldSatisfy` ("coverage: 5 #ASSERT: 2 decided by evaluation, not re-proved; 3 obligations: 3 proved, 0 refuted, 0 unknown" `isInfixOf`)

  -- Monotonicity cannot tell the two forms apart, because the bug is in the
  -- size of the rebate and not in its direction: with the FLOOR out of the
  -- income excess it is proved of both, and only the ceiling is refuted.
  it "proves monotonicity of both rates-rebate forms, so only the ceiling finds the bug" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", rebateNoFloorFixture]
    code `shouldBe` ExitFailure 2
    verdictOf 75 sout `shouldBe` "proved"
    verdictOf 78 sout `shouldBe` "proved"
    verdictOf 81 sout `shouldBe` "refuted"
    unwords (rowFor 81 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)
    verdictOf 84 sout `shouldBe` "proved"
    sout `shouldSatisfy` ("coverage: 4 #ASSERT: 0 decided by evaluation, not re-proved; 4 obligations: 3 proved, 1 refuted, 0 unknown" `isInfixOf`)

  it "fails with a named reason when Z3_EXE names a file that does not exist" $ do
    Output code _ serr <- runL4WithEnvExtra [("Z3_EXE", "/nonexistent/z3")] bin ["prove", assumedFixture]
    code `shouldBe` ExitFailure 1
    serr `shouldSatisfy` ("Z3_EXE is set to /nonexistent/z3, which does not exist" `isInfixOf`)

  -- On Windows, a program's own search for an executable tries the current
  -- directory before PATH: a z3.exe left in a folder of rules would be run by
  -- whoever runs `l4 prove` there (from main's #938).
  it "looks for z3 on PATH, never in the current directory" $
    withStubSolvers [] \dir env -> do
      let rules = dir </> "rules"
      createDirectory rules
      writeStub dir (rules </> "z3") "z3" stubUnsat
      copyFile assumedFixture (rules </> "rules.l4")
      Output code _ serr <- runL4In (Just rules) (Just env) bin ["prove", "rules.l4"]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("no SMT solver found" `isInfixOf`)
      timesStarted dir "z3" `shouldReturn` 0
      -- the same z3, on PATH, is found and asked
      let onPath = ("PATH", rules) : [ kv | kv@(k, _) <- env, k /= "PATH" ]
      Output code' _ _ <- runL4In (Just rules) (Just onPath) bin ["prove", "rules.l4"]
      code' `shouldNotBe` ExitFailure 1
      timesStarted dir "z3" `shouldReturn` 1

  -- The VS Code extension ships the pinned z3 beside l4, and links l4 onto PATH:
  -- the shipped z3 is the one asked, before any on PATH (from main's #978).
  it "uses the z3 beside l4 before one on PATH, also through a link to l4" $
    withStubSolvers [("z3", stubUnsat)] \dir env -> do
      let shipped = dir </> "shipped"
          l4 = shipped </> "bin" </> takeFileName bin
      createDirectoryIfMissing True (shipped </> "bin")
      copyFile bin l4
      writeStub shipped (shipped </> "bin" </> "z3") "z3" stubUnsat
      Output code _ _ <- runL4WithEnv (Just env) l4 ["prove", assumedFixture]
      code `shouldNotBe` ExitFailure 1
      timesStarted shipped "z3" `shouldReturn` 1
      timesStarted dir "z3" `shouldReturn` 0
      -- Windows needs a privilege to make a link, which a test cannot count on
      -- (withStubSolvers is already pending there)
      when (Info.os /= "mingw32") do
        let link = dir </> "link" </> "l4"
        createDirectory (dir </> "link")
        createFileLink l4 link
        Output code' _ _ <- runL4WithEnv (Just env) link ["prove", assumedFixture]
        code' `shouldNotBe` ExitFailure 1
        timesStarted shipped "z3" `shouldReturn` 2
        timesStarted dir "z3" `shouldReturn` 0

  it "writes portable SMT-LIB2 with every user name prefixed, and needs no solver to do it (R-V6)" $
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      Output code sout _ <- runL4 bin ["prove", numbersFixture, "--emit-smt", dir]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("no solver was run" `isInfixOf`)
      files <- listDirectory dir
      -- five obligations, and the premises of the one on line 15, an implication;
      -- what is asked in parts goes to a folder of its own
      length (filter (".smt2" `isSuffixOf`) files) `shouldBe` 6
      filter (not . (".smt2" `isSuffixOf`)) files `shouldBe` ["parts"]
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
      pi' `shouldSatisfy` ("; l4 prove: the negation of the #ASSERT at numbers.l4:22:" `isPrefixOf`)
      twice <- readFile (dir </> "numbers-12-1.smt2")
      twice `shouldSatisfy` ("(define-fun |l4_twice|" `isInfixOf`)

  it "gives two #ASSERTs on one source line two scripts, named by line and column" $
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      Output code _ _ <- runL4 bin ["prove", sameLineFixture, "--emit-smt", dir]
      code `shouldBe` ExitSuccess
      files <- listDirectory dir
      sort files `shouldBe` ["same-line-6-1.smt2", "same-line-6-13.smt2"]
      first <- readFile (dir </> "same-line-6-1.smt2")
      second <- readFile (dir </> "same-line-6-13.smt2")
      first `shouldSatisfy` ("(assert (not (and |l4.defined| |l4.goal|)))" `isInfixOf`)
      first `shouldSatisfy` ("(define-fun |l4.goal| () Bool |l4_b|)" `isInfixOf`)
      second `shouldSatisfy` ("(define-fun |l4.goal| () Bool (not |l4_b|))" `isInfixOf`)

  -- Audit of #784, finding 1: two parameter names a lossy sanitiser mapped to
  -- one symbol gave duplicate binders, and z3's shadowing turned a FALSE
  -- assertion into "proved".
  it "keeps two parameters whose names differ only in `|` and `_` apart" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", collideFixture]
    code `shouldBe` ExitFailure 2
    verdictOf 12 sout `shouldBe` "refuted"
    unwords (rowFor 12 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

  -- Finding 2: every zero-parameter WHERE or LET looped (<<loop>>).
  it "lowers zero-parameter WHERE and LET locals, including one that reads another" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", localsFixture]
    code `shouldBe` ExitFailure 2
    verdictOf 14 sout `shouldBe` "proved"
    verdictOf 17 sout `shouldBe` "proved"
    verdictOf 20 sout `shouldBe` "refuted"

  -- Finding 3: a decided FALSE, or a decided raise, is a failing file.
  it "exits 2 when the evaluator decides an #ASSERT FALSE or it raises" $ do
    Output code sout _ <- runL4 bin ["prove", decidedFailFixture]
    code `shouldBe` ExitFailure 2
    verdictOf 3 sout `shouldBe` "decided"
    verdictOf 4 sout `shouldBe` "decided"

  -- Finding 4: a counterexample prints exactly, so it reproduces under l4 run.
  it "prints a counterexample that is not a whole number exactly" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", exactFixture]
    code `shouldBe` ExitFailure 2
    unwords (rowFor 6 sout) `shouldSatisfy` ("counterexample: x = 4 DIVIDED BY 3" `isInfixOf`)

  -- Finding 6 (the audit's numbering): an unwritable --emit-smt directory is
  -- a one-line refusal, not a raw exception.
  -- A directory inside a file cannot be made on any platform, where
  -- /dev/null/x is POSIX only (main's #938 made this Windows-safe).
  it "refuses an --emit-smt directory it cannot create in one line, exit 1" $
    withSystemTempDirectory "l4-prove-emit" \tmp -> do
      let file = tmp </> "a-file"
          target = file </> "x"
      writeFile file ""
      Output code _ serr <- runL4 bin ["prove", numbersFixture, "--emit-smt", target]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` (("l4 prove: cannot write the scripts to " <> target) `isInfixOf`)
      serr `shouldNotSatisfy` ("CallStack" `isInfixOf`)
      length (lines serr) `shouldBe` 1
      listDirectory tmp `shouldReturn` ["a-file"]

  -- The numbering suffix for a second binder of one spelling (`x#2`) must not
  -- meet a binder whose own name is `x#2`: '#' is escaped inside names.
  it "keeps a shadowed name's numbered symbol apart from a name spelled `x#2`" $
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      Output code _ _ <- runL4 bin ["prove", hashNameFixture, "--emit-smt", dir]
      code `shouldBe` ExitSuccess
      script <- readFile (dir </> "hash-name-15-1.smt2")
      script `shouldSatisfy` ("(declare-const |l4_x| Real)" `isInfixOf`)
      script `shouldSatisfy` ("(declare-const |l4_x#2| Real)" `isInfixOf`)
      script `shouldSatisfy` ("(declare-const |l4_x_h2| Real)" `isInfixOf`)

  -- cvc5 1.1.2 refuses a quoted symbol as the index of `_ is` (measured
  -- 2026-12-03), and SMT-LIB makes `|c|` and `c` one symbol when `c` is
  -- simple, so a tester's constructor is written bare; its declaration keeps
  -- the bars. A tester comes from a pattern (`CONSIDER`, as here) or from a
  -- field read on a type with several constructors (the next test).
  it "writes a constructor's tester with the constructor bare, the spelling cvc5 1.1.2 needs" $
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      Output code _ _ <- runL4 bin ["prove", recordsFixture, "--emit-smt", dir]
      code `shouldBe` ExitSuccess
      script <- readFile (dir </> "records-19-1.smt2")
      script `shouldSatisfy` ("((_ is l4C_red) |l4p_c|)" `isInfixOf`)
      script `shouldNotSatisfy` ("(_ is |" `isInfixOf`)
      script `shouldSatisfy` ("((|l4C_red|) (|l4C_green|) (|l4C_blue|))" `isInfixOf`)

  it "writes the tester of a field read on a type with several constructors bare too" $
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      Output code _ _ <- runL4 bin ["prove", fieldReadFixture, "--emit-smt", dir]
      code `shouldBe` ExitSuccess
      script <- readFile (dir </> "field-read-12-1.smt2")
      script `shouldSatisfy` ("(_ is l4C_circle)" `isInfixOf`)
      script `shouldNotSatisfy` ("(_ is |" `isInfixOf`)

  -- A choice name with a space, and a second `red`, would need bars as they
  -- stand; they are spelled in simple-symbol characters instead.
  it "spells a spaced choice name and a shared one so that their testers are bare too" $
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      Output code _ _ <- runL4 bin ["prove", ctorNamesFixture, "--emit-smt", dir]
      code `shouldBe` ExitSuccess
      script <- readFile (dir </> "ctor-names-34-1.smt2")
      script `shouldSatisfy` ("(_ is l4C_pale_u20_blue)" `isInfixOf`)
      script `shouldSatisfy` ("(_ is l4C_red)" `isInfixOf`)
      script `shouldSatisfy` ("(_ is l4C_red_2)" `isInfixOf`)
      script `shouldNotSatisfy` ("(_ is |" `isInfixOf`)

  it "proves and refutes over those names, reading a spelled constructor back from the model" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", ctorNamesFixture]
    code `shouldBe` ExitFailure 2
    verdictOf 34 sout `shouldBe` "proved"
    verdictOf 38 sout `shouldBe` "refuted"
    unwords (rowFor 38 sout) `shouldSatisfy` ("counterexample: y = red, x = `pale blue`" `isInfixOf`)
    unwords (rowFor 38 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

  it "refutes an assertion over the three, the evaluator agreeing" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", hashNameFixture]
    code `shouldBe` ExitFailure 2
    verdictOf 15 sout `shouldBe` "refuted"
    unwords (rowFor 15 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

  -- STARGAZY audit of #784: a projection out of a constructor needs only its
  -- own field defined, as L4 evaluates only the fields it reads.
  it "proves an assertion that reads one field of a record whose other field would raise" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", lazyFieldFixture]
    code `shouldBe` ExitSuccess
    verdictOf 16 sout `shouldBe` "proved"

  -- A solver that says "unsat" to everything stands for a wrong encoding that
  -- proves too much, and a z3 that is right cannot show what the evaluator's
  -- check of a proof misses: so each of these asserts something that is false
  -- at a point only a careful enough check tries, and the check must find it.
  describe "the evaluator's check of a proof, against a solver that says unsat to everything" $ do
    let againstUnsat fixture body = withStubSolvers [("z3", stubUnsat)] \_ env -> do
          out <- runL4WithEnv (Just env) bin ["prove", fixture]
          body out

    it "tries a number the rule mentions, however many it mentions" $
      againstUnsat sampleLiteralsFixture \(Output code sout _) -> do
        code `shouldBe` ExitFailure 4
        verdictOf 9 sout `shouldBe` "ENCODING"
        unwords (rowFor 9 sout) `shouldSatisfy` ("at x = 5000 the evaluator says it is FALSE" `isInfixOf`)

    it "does not give two inputs the same value at every point" $
      againstUnsat sampleDiagonalFixture \(Output code sout _) -> do
        code `shouldBe` ExitFailure 4
        verdictOf 9 sout `shouldBe` "ENCODING"
        unwords (rowFor 9 sout) `shouldSatisfy` ("the evaluator says it is FALSE" `isInfixOf`)

    it "tries a number held three records deep at more than one value" $
      againstUnsat sampleDeepFixture \(Output code sout _) -> do
        code `shouldBe` ExitFailure 4
        map (`verdictOf` sout) [10, 11] `shouldBe` ["ENCODING", "ENCODING"]

    it "says which constructors no sample value could use, when every value built with one is too large" $
      againstUnsat sampleBigArmFixture \(Output code sout _) -> do
        code `shouldBe` ExitSuccess
        verdictOf 79 sout `shouldBe` "proved"
        unwords (rowFor 79 sout) `shouldSatisfy` ("no value built with `Big` was small enough to check" `isInfixOf`)

  -- The points themselves: against a solver that says "unsat" to everything,
  -- each assertion below is false at points that a scheme which lost one of
  -- them would never try, and the check must find it.
  describe "the points of the evaluator's check of a proof, against a solver that says unsat to everything" $ do
    let againstUnsat fixture body = withStubSolvers [("z3", stubUnsat)] \_ env -> do
          out <- runL4WithEnv (Just env) bin ["prove", fixture]
          body out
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
        forM_ [14, 16, 18] \n -> do
          verdictOf n sout `shouldBe` "ENCODING"
          let vs = valuesAt n sout
          length vs `shouldSatisfy` (>= 2)
          vs `shouldSatisfy` (\xs -> case xs of { (v : rest) -> all (== v) rest; [] -> False })
        verdictOf 21 sout `shouldBe` "proved"
        unwords (rowFor 21 sout) `shouldSatisfy` ("the evaluator agreed at 64 sample points" `isInfixOf`)
        -- two inputs of nine values each: 81 combinations, and 64 of them asked
        verdictOf 25 sout `shouldBe` "proved"
        unwords (rowFor 25 sout) `shouldSatisfy` ("the evaluator agreed at 64 sample points" `isInfixOf`)

    -- every input takes the smallest number the rule writes, not the first input alone
    it "gives the second input the smallest number the rule writes, with ten numbers written" $
      againstUnsat sampleFirstLiteralFixture \(Output code sout _) -> do
        code `shouldBe` ExitFailure 4
        verdictOf 10 sout `shouldBe` "ENCODING"
        unwords (rowFor 10 sout) `shouldSatisfy` ("y = 1001" `isInfixOf`)

    -- zero and a half are kept, and so are numbers across the whole range
    it "keeps a half, and the largest of the numbers a rule writes, when it writes sixty-six" $
      againstUnsat sampleManyLiteralsFixture \(Output code sout _) -> do
        code `shouldBe` ExitFailure 4
        verdictOf 11 sout `shouldBe` "ENCODING"
        unwords (rowFor 11 sout) `shouldSatisfy` ("at x = 0.5 the evaluator says it is FALSE" `isInfixOf`)
        verdictOf 12 sout `shouldBe` "ENCODING"
        unwords (rowFor 12 sout) `shouldSatisfy` ("at x = 65001 the evaluator says it is FALSE" `isInfixOf`)

    -- the options of a choice take turns
    it "tries the second option of a choice before the first has a second value" $
      againstUnsat sampleOptionsFixture \(Output code sout _) -> do
        code `shouldBe` ExitFailure 4
        verdictOf 16 sout `shouldBe` "ENCODING"
        unwords (rowFor 16 sout) `shouldSatisfy` ("p = Beta OF" `isInfixOf`)

    -- the budget never costs a choice an option that is cheap to try, and says when it
    -- stopped the check
    it "tries the second option of a choice whose first holds a huge record, and says the check stopped" $
      againstUnsat sampleBudgetArmFixture \(Output code sout _) -> do
        code `shouldBe` ExitFailure 4
        verdictOf 82 sout `shouldBe` "ENCODING"
        unwords (rowFor 82 sout) `shouldSatisfy` ("b = Other OF" `isInfixOf`)
        verdictOf 83 sout `shouldBe` "proved"
        unwords (rowFor 83 sout) `shouldSatisfy` ("it stopped adding points when the values given to the evaluator came to a million parts" `isInfixOf`)

  -- The levels together, in the binary: each assertion is false at one point
  -- that only a combination that holds at every level reaches (two fields of one
  -- record, a choice beside a number, a number past the first ones written), so
  -- the stub that says unsat must be caught by the check at each.
  describe "the check of a proof, at the levels together, against a solver that says unsat to everything" $ do
    let againstUnsat fixture body = withStubSolvers [("z3", stubUnsat)] \_ env -> do
          out <- runL4WithEnv (Just env) bin ["prove", fixture]
          body out
        defectAt n sout = do
          verdictOf n sout `shouldBe` "ENCODING"
          unwords (rowFor n sout) `shouldSatisfy` ("the evaluator says it is FALSE" `isInfixOf`)

    it "finds the largest number of thirty written with two inputs, one in the upper half, and one of forty held by a choice" $
      againstUnsat sampleUpperLiteralFixture \(Output code sout _) -> do
        code `shouldBe` ExitFailure 4
        forM_ [24, 25, 26] \n -> defectAt n sout
        unwords (rowFor 24 sout) `shouldSatisfy` ("x = 30001" `isInfixOf`)
        unwords (rowFor 25 sout) `shouldSatisfy` ("y = 25001" `isInfixOf`)
        unwords (rowFor 26 sout) `shouldSatisfy` ("p = Alpha OF 35001" `isInfixOf`)

    it "finds what is false only where two fields of one record meet: two choices, a choice and a number, two equal numbers" $
      againstUnsat sampleRecordsFixture \(Output code sout _) -> do
        code `shouldBe` ExitFailure 4
        forM_ [37, 38, 39, 40, 41] \n -> defectAt n sout

    it "finds what is false only where two choices of one record are both Alpha, with no number written" $
      againstUnsat sampleRecordsBareFixture \(Output code sout _) -> do
        code `shouldBe` ExitFailure 4
        defectAt 15 sout

    it "names the options no point used when the budget stopped the check, and does not try each of twelve huge options" $
      againstUnsat sampleCtorsFixture \(Output code sout _) -> do
        code `shouldBe` ExitSuccess
        verdictOf 93 sout `shouldBe` "proved"
        let row = unwords (rowFor 93 sout)
        row `shouldSatisfy` ("the evaluator agreed at 6 sample points" `isInfixOf`)
        row `shouldSatisfy` ("and no point used `X7`, `X8`, `X9`, `X10`, `X11`, `X12`" `isInfixOf`)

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
        r <- runL4WithinEnv 20 (Just env) bin ["prove", deepRecordsCostFixture]
        Output code sout _ <- maybe (expectationFailure "l4 prove took more than 20 seconds" >> fail "l4 prove took more than 20 seconds") pure r
        code `shouldBe` ExitFailure 3
        verdictOf 126 sout `shouldBe` "unknown"
        unwords (rowFor 126 sout) `shouldSatisfy` ("the smallest value of the type of `x` is too large for the evaluator to check a proof against" `isInfixOf`)

    -- a record that holds the two before it, so that a value of the last has
    -- more parts than anything could hold, and every record above the size
    -- has a first field with no value that small
    it "finds that a record built from the two before it, thirty-six levels up, is too large to check against in seconds" $
      withStubSolvers [("z3", stubUnsat)] \_ env -> do
        r <- runL4WithinEnv 20 (Just env) bin ["prove", deepDagCostFixture]
        Output code sout _ <- maybe (expectationFailure "l4 prove took more than 20 seconds" >> fail "l4 prove took more than 20 seconds") pure r
        code `shouldBe` ExitFailure 3
        verdictOf 164 sout `shouldBe` "unknown"
        unwords (rowFor 164 sout) `shouldSatisfy` ("the smallest value of the type of `r` is too large for the evaluator to check a proof against" `isInfixOf`)

    -- the values of the inner choice are the same for every option of the outer
    it "proves a choice of a hundred and twelve options that each hold a choice of as many, in seconds" $
      withStubSolvers [("z3", stubUnsat)] \_ env -> do
        r <- runL4WithinEnv 10 (Just env) bin ["prove", choiceOfChoicesCostFixture]
        Output code sout _ <- maybe (expectationFailure "l4 prove took more than 10 seconds" >> fail "l4 prove took more than 10 seconds") pure r
        code `shouldBe` ExitSuccess
        verdictOf 240 sout `shouldBe` "proved"
        unwords (rowFor 240 sout) `shouldSatisfy` ("the evaluator agreed at 64 sample points" `isInfixOf`)

  describe "the size of the evaluator's check of a proof" $ do
    it "asks at a few points, and not sixty-four, of two records of about a hundred thousand parts each" $
      withStubSolvers [("z3", stubUnsat)] \_ env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", sampleWideFixture]
        code `shouldBe` ExitSuccess
        verdictOf 60 sout `shouldBe` "proved"
        unwords (rowFor 60 sout) `shouldSatisfy` ("the evaluator agreed at 6 sample points" `isInfixOf`)

  -- The backstop: a question whose full text would be enormous is not sent to a
  -- solver. Eight CONSIDERs, each the subject of the next, reach it; six do not.
  describe "the backstop on the size of a question" $ do
    it "calls eight CONSIDERs nested as subjects too large to send to a solver, and does not ask the solver" $
      withStubSolvers [("z3", stubUnsat)] \dir env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", backstopFixture]
        code `shouldBe` ExitFailure 3
        verdictOf 13 sout `shouldBe` "unknown"
        unwords (rowFor 13 sout) `shouldSatisfy` ("too large to send to a solver" `isInfixOf`)
        wasAsked dir "z3" `shouldReturn` False

    it "sends six CONSIDERs nested as subjects to the solver" $
      withStubSolvers [("z3", stubUnsat)] \dir env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", backstopSixFixture]
        code `shouldBe` ExitSuccess
        verdictOf 10 sout `shouldBe` "proved"
        wasAsked dir "z3" `shouldReturn` True

  describe "the check of a proof" $ do
    it "asks the evaluator at values of a record nested three deep, and not at none" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", nestedDeepFixture]
      code `shouldBe` ExitSuccess
      verdictOf 17 sout `shouldBe` "proved"
      unwords (rowFor 17 sout) `shouldNotSatisfy` ("at 0 sample points" `isInfixOf`)

    -- An assertion over a type with no value: a proof could not be checked, so
    -- none is given (z3 itself, asked, rejects the type as not well-founded,
    -- which used to be reported as an ENCODING DEFECT). The solver is not asked:
    -- the stub that says `unsat` is the evidence, a z3 that would have said so.
    it "does not report a proof it had no value to check, and does not ask the solver for one" $
      withStubSolvers [("z3", Says "unsat\n(error \"cannot get value unless after a SAT or UNKNOWN response.\")" 0)] \dir env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", noValuesFixture]
        code `shouldBe` ExitFailure 3
        verdictOf 12 sout `shouldBe` "unknown"
        unwords (rowFor 12 sout) `shouldSatisfy` ("the type `Forever` contains itself and has no other form, which the solver cannot represent" `isInfixOf`)
        wasAsked dir "z3" `shouldReturn` False

    it "gives the same answer with the real solver, where it used to be an ENCODING DEFECT" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", noValuesFixture]
      code `shouldBe` ExitFailure 3
      verdictOf 12 sout `shouldBe` "unknown"
      sout `shouldNotSatisfy` ("ENCODING DEFECT" `isInfixOf`)

    -- a type with no values held in a field of one that has some: z3 rejects the
    -- whole script, so the check has to look through the fields
    it "refuses a type with no values held in a field of a type that has values, as unknown" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", noValueFieldFixture]
      code `shouldBe` ExitFailure 3
      verdictOf 18 sout `shouldBe` "unknown"
      unwords (rowFor 18 sout) `shouldSatisfy` ("the type `Loop` contains itself and has no other form, which the solver cannot represent" `isInfixOf`)
      sout `shouldNotSatisfy` ("ENCODING DEFECT" `isInfixOf`)

  -- A field's selector is a symbol of its own, one for each definition of a
  -- field, whatever its name; two of one name were once one symbol, and the
  -- run was reported as an ENCODING DEFECT before any solver saw it.
  describe "the names of fields in the script" $ do
    it "gives two constructors of one type that share a field name a selector each" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", dupFieldFixture]
      code `shouldBe` ExitSuccess
      verdictOf 11 sout `shouldBe` "proved"

    it "gives two imported types of one name, each with a field of one name, a selector each" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", sameFieldFixture]
      code `shouldBe` ExitFailure 2
      verdictOf 11 sout `shouldBe` "refuted"
      unwords (rowFor 11 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

  -- Where the encoding is stricter than the evaluator, a counterexample the
  -- evaluator does not share is reported as an ENCODING DEFECT, though nothing
  -- is wrong with the rule: these run the cases that were. Each assertion starts
  -- with a test of x that always holds, so that the evaluator cannot decide the
  -- assertion by itself and it is an obligation.
  describe "what the evaluator looks at" $ do
    it "does not evaluate the subject of a CONSIDER that only a variable or OTHERWISE binds, or a field no pattern or body reads" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", lazySubjectFixture]
      code `shouldBe` ExitFailure 2
      map (`verdictOf` sout) [13, 15, 17] `shouldBe` ["proved", "proved", "proved"]
      map (`verdictOf` sout) [19, 21] `shouldBe` ["refuted", "refuted"]
      sout `shouldNotSatisfy` ("ENCODING DEFECT" `isInfixOf`)

    it "stops comparing two records at the first field that differs, and does not look at the fields of two constructors" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", lazyEqualsFixture]
      code `shouldBe` ExitFailure 2
      map (`verdictOf` sout) [17, 21] `shouldBe` ["proved", "proved"]
      map (`verdictOf` sout) [19, 23] `shouldBe` ["refuted", "refuted"]
      sout `shouldNotSatisfy` ("ENCODING DEFECT" `isInfixOf`)

    it "matches the parts of a constructor pattern in turn, and does not evaluate one after the first that fails to match" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", lazySubpatternFixture]
      code `shouldBe` ExitFailure 2
      verdictOf 15 sout `shouldBe` "proved"
      verdictOf 19 sout `shouldBe` "refuted"
      unwords (rowFor 19 sout) `shouldSatisfy` ("the evaluator agrees: the assertion raises there" `isInfixOf`)
      sout `shouldNotSatisfy` ("ENCODING DEFECT" `isInfixOf`)

  -- The script asks the solver for the two parts of the negated assertion
  -- (`l4.defined` and `l4.goal`), and what the evaluator finds at the model
  -- has to be what they say. Stub solvers give models that disagree: a real
  -- solver does so only when the encoding is wrong.
  describe "the solver's own reading of its model" $ do
    let sat defined goal x = Says ("sat\n((l4_x " <> x <> ") (l4.defined " <> defined <> ") (l4.goal " <> goal <> "))") 0

    -- The solver reached the failure as a raise and L4 as FALSE: the encoding
    -- was stricter than L4, which cannot hide a failure. A counterexample, with a note.
    it "reports as refuted, with a note, a counterexample where the solver says the assertion raises and the evaluator says it is FALSE" $
      withStubSolvers [("z3", sat "false" "false" "(- 1.0)")] \_ env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", secondFailsFixture]
        code `shouldBe` ExitFailure 2
        verdictOf 6 sout `shouldBe` "refuted"
        unwords (rowFor 6 sout) `shouldSatisfy` ("the evaluator agrees: the assertion is FALSE there (the solver counted it as raising" `isInfixOf`)
        -- no record is in the file, so the note does not blame one
        unwords (rowFor 6 sout) `shouldSatisfy` ("this command reads it more strictly than L4 does" `isInfixOf`)
        unwords (rowFor 6 sout) `shouldNotSatisfy` ("record" `isInfixOf`)

    it "reports a counterexample where the solver says the assertion is FALSE and the evaluator says it raises" $
      withStubSolvers [("z3", sat "true" "false" "0.0")] \_ env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", raisesFixture]
        code `shouldBe` ExitFailure 4
        verdictOf 9 sout `shouldBe` "ENCODING"
        unwords (rowFor 9 sout) `shouldSatisfy` ("the solver says the assertion is FALSE at x = 0, but the evaluator says it raises there" `isInfixOf`)

    it "reports a counterexample where the solver's values say the assertion holds and the evaluator says it is FALSE" $
      withStubSolvers [("z3", sat "true" "true" "(- 1.0)")] \_ env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", secondFailsFixture]
        code `shouldBe` ExitFailure 4
        unwords (rowFor 6 sout) `shouldSatisfy` ("the solver says the assertion holds at x = -1, but the evaluator says it is FALSE there" `isInfixOf`)

    it "still reports a counterexample where the two agree, whether FALSE or a raise" $ do
      withStubSolvers [("z3", sat "true" "false" "(- 1.0)")] \_ env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", secondFailsFixture]
        code `shouldBe` ExitFailure 2
        unwords (rowFor 6 sout) `shouldSatisfy` ("the evaluator agrees: the assertion is FALSE there" `isInfixOf`)
      withStubSolvers [("z3", sat "false" "false" "0.0")] \_ env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", raisesFixture]
        code `shouldBe` ExitFailure 2
        unwords (rowFor 9 sout) `shouldSatisfy` ("the evaluator agrees: the assertion raises there" `isInfixOf`)

    it "reports as refuted, with a note, and as an ENCODING DEFECT, the two assertions that a record read whole turns the wrong way" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", strictRuleFalseFixture]
      code `shouldBe` ExitFailure 4
      verdictOf 19 sout `shouldBe` "refuted"
      unwords (rowFor 19 sout) `shouldSatisfy` ("the evaluator agrees: the assertion is FALSE there (the solver counted it as raising" `isInfixOf`)
      -- a record is in the file, and is the known reason
      unwords (rowFor 19 sout) `shouldSatisfy` ("this command reads a record more strictly than L4 does" `isInfixOf`)
      verdictOf 22 sout `shouldBe` "ENCODING"
      unwords (rowFor 22 sout) `shouldSatisfy` ("the solver counted the assertion as undefined at x = 0, but the evaluator says it holds there" `isInfixOf`)

  describe "the help" $ do
    it "gives exit status 0 as the page does: nothing refuted, unknown or in defect" $ do
      Output _ help _ <- runL4 bin ["prove", "--help"]
      help `shouldSatisfy` ("0 nothing refuted, unknown or in defect" `isInfixOf`)
      help `shouldNotSatisfy` ("0 every obligation proved" `isInfixOf`)

    -- An #ASSERT the evaluator decides is TRUE (exit 0), FALSE (2), raises (2) or
    -- is a REFUSE (0), and one it stops at a limit is unknown and stops the run
    -- (1), as measured; the text of the statuses says all of that, and no status
    -- is changed by saying so.
    it "says that a REFUSE the evaluator decided keeps exit status 0, and it does" $ do
      Output _ help _ <- runL4 bin ["prove", "--help"]
      help `shouldSatisfy` ("came out TRUE or was a" `isInfixOf`)
      help `shouldSatisfy` ("REFUSE, the rule's own answer" `isInfixOf`)
      Output code sout _ <- runL4 bin ["prove", refuseExitFixture]
      code `shouldBe` ExitSuccess
      verdictOf 8 sout `shouldBe` "decided"
      unwords (rowFor 8 sout) `shouldSatisfy` ("by evaluation: refused: " `isInfixOf`)

    it "says that an evaluation stopped at a limit gives status 1, and it does" $ do
      Output _ help _ <- runL4 bin ["prove", "--help"]
      help `shouldSatisfy` ("went past --eval-timeout or --max-eval-memory-mb" `isInfixOf`)
      Output code sout _ <- runL4InAMinute bin ["prove", "--eval-timeout", "1", "--max-eval-memory-mb", "200", evalLimitFixture]
      code `shouldBe` ExitFailure 1
      verdictOf 10 sout `shouldBe` "unknown"
      unwords (rowFor 10 sout) `shouldSatisfy` ("the evaluator stopped at a limit before it could decide it" `isInfixOf`)

    -- legalese/l4-ide#1322: this rule took 5 GB in 11 seconds. Only its own
    -- assertion is unknown for it, and the row says how to allow more.
    it "stops an evaluation that uses too much memory though no limit was given, and answers the other assertions" $
      withStubSolvers [("z3", ByPosition [("eval-limit-after.l4:12:", Says "unknown" 0)] stubUnsat)] \_ env -> do
        Output code sout serr <- runL4WithEnv (Just env) bin ["prove", evalLimitAfterFixture]
        -- 2, for the assertion on line 12, which fails at 0: the solver says
        -- nothing of it, and a trial of values, which is evaluation too, finds
        -- that after the stop
        code `shouldBe` ExitFailure 2
        verdictOf 11 sout `shouldBe` "proved"
        verdictOf 12 sout `shouldBe` "refuted"
        unwords (rowFor 12 sout) `shouldSatisfy` ("the solver said unknown" `isInfixOf`)
        verdictOf 18 sout `shouldBe` "unknown"
        unwords (words (unwords (rowFor 18 sout))) `shouldSatisfy` ("it used more than 2048 MB of memory." `isInfixOf`)
        unwords (words (unwords (rowFor 18 sout))) `shouldSatisfy` ("--max-memory-mb N to change the limit, and --max-memory-mb none to remove it" `isInfixOf`)
        serr `shouldNotSatisfy` ("I stopped the run" `isInfixOf`)

    it "takes another memory limit from --max-memory-mb, and none, and refuses 0" $ do
      Output code sout _ <- runL4InAMinute bin ["prove", "--max-memory-mb", "200", evalLimitFixture]
      code `shouldBe` ExitFailure 3
      unwords (rowFor 10 sout) `shouldSatisfy` ("used more than 200 MB of memory" `isInfixOf`)
      -- with no such limit, the next one stops it
      Output _ _ serr <- runL4InAMinute bin ["prove", "--max-memory-mb", "none", "--eval-timeout", "1", evalLimitFixture]
      serr `shouldSatisfy` ("took longer than 1 second (--eval-timeout)" `isInfixOf`)
      Output code' _ serr' <- runL4 bin ["prove", "--max-memory-mb", "0", evalLimitFixture]
      code' `shouldNotBe` ExitSuccess
      serr' `shouldSatisfy` ("expected a whole number above 0, or none" `isInfixOf`)

    -- The stop is of the whole run, not of the one assertion: the check of a
    -- solver's answer runs after every evaluation, so it finds the evaluator
    -- stopped, and every obligation the solver answered is unknown; one whose
    -- question the solver rejected is still an encoding defect; and the status
    -- is 1 either way.
    it "says that a stop at an evaluation limit makes every obligation the solver answered unknown, leaves a rejected question an encoding defect, and exits 1 either way, and it does" $ do
      Output _ help _ <- runL4 bin ["prove", "--help"]
      let ls = lines help
      ls `shouldContain` ["  after the report, in which every obligation the solver answered is"]
      ls `shouldContain` ["  the solver rejected is still an encoding defect, and the status is 1"]
      withStubSolvers [("z3", stubUnsat)] \_ env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", "--eval-timeout", "1", "--max-eval-memory-mb", "200", evalLimitAfterFixture]
        code `shouldBe` ExitFailure 1
        forM_ [11, 12] \n -> do
          verdictOf n sout `shouldBe` "unknown"
          unwords (rowFor n sout) `shouldSatisfy` ("stopped at a limit" `isInfixOf`)
      withStubSolvers [("z3", Says "(error \"boom\")" 0)] \_ env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", "--eval-timeout", "1", "--max-eval-memory-mb", "200", evalLimitAfterFixture]
        code `shouldBe` ExitFailure 1
        verdictOf 11 sout `shouldBe` "ENCODING"

    -- A solver that crashes or runs out of memory has given no answer, and
    -- cvc5 is asked next, as after a timeout; the help said only "unknown".
    it "says that a solver that crashes or runs out of memory leaves the assertion to cvc5, which gets the very question" $ do
      Output _ help _ <- runL4 bin ["prove", "--help"]
      let ls = lines help
      ls `shouldContain` ["  gives no answer (a timeout, a crash, running out of memory, or its own"]
      ls `shouldContain` ["  nothing, prints what cannot be read, says unknown, or runs out of"]
      ls `shouldContain` ["  memory. The question that used up z3's memory is the one given to"]
      -- and that cvc5's exit statuses are unmeasured, so its output is read whatever its status
      ls `shouldContain` ["  cvc5's exit statuses have not been measured, so its output is read"]

  -- A local definition and the argument of a ROUND are each bound once in the
  -- solver's question, so a chain of them does not multiply it; a limit stays as
  -- a backstop, and is met where the question is large for another reason.
  describe "the size of the question" $ do
    it "proves a chain of twenty-two local definitions that each double the one before, and a short one" $ withZ3 $ do
      Output code sout _ <- runL4InAMinute bin ["prove", localsChainFixture]
      code `shouldBe` ExitSuccess
      verdictOf 53 sout `shouldBe` "proved"
      verdictOf 54 sout `shouldBe` "proved"

    it "proves ROUNDs inside ROUNDs, and local definitions that are each a ROUND of the one before, twelve deep" $ withZ3 $ do
      Output code sout _ <- runL4InAMinute bin ["prove", roundsFixture]
      code `shouldBe` ExitFailure 2
      map (`verdictOf` sout) [30, 31] `shouldBe` ["proved", "proved"]
      verdictOf 33 sout `shouldBe` "refuted"
      unwords (rowFor 33 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

    it "proves a banded rule of twenty-four local definitions, each used three times, and refutes its unguarded form" $ withZ3 $ do
      Output code sout _ <- runL4InAMinute bin ["prove", bandsFixture]
      code `shouldBe` ExitFailure 2
      verdictOf 38 sout `shouldBe` "proved"
      verdictOf 40 sout `shouldBe` "refuted"
      unwords (rowFor 40 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

    -- what a local can raise is charged where it is used, not where it is bound
    it "charges what a shared local can raise where it is used" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", localsSharedFixture]
      code `shouldBe` ExitFailure 2
      map (`verdictOf` sout) [46, 49, 53, 57] `shouldBe` replicate 4 "proved"
      map (`verdictOf` sout) [51, 55] `shouldBe` ["refuted", "refuted"]
      forM_ [51, 55] \n -> unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agrees: the assertion raises there" `isInfixOf`)
      sout `shouldNotSatisfy` ("ENCODING DEFECT" `isInfixOf`)

    -- a shared local first used in a nested LET, in a CONSIDER arm, in a compared
    -- record, in a rule called twice, as a CONSIDER subject, and in both arms of
    -- an IF: all nine rows, each the verdict its comment in the file says
    it "gives the right verdict for a shared local first used in each tricky scope, on all nine assertions" $ withZ3 $ do
      Output code sout _ <- runL4InAMinute bin ["prove", localsTrickyFixture]
      code `shouldBe` ExitFailure 2
      map (`verdictOf` sout) [32, 34, 38, 40, 42, 44, 46, 48, 50]
        `shouldBe` ["proved", "proved", "refuted", "proved", "proved", "refuted", "refuted", "proved", "proved"]
      forM_ [38, 44, 46] \n -> unwords (rowFor n sout) `shouldSatisfy` ("counterexample: x = 0" `isInfixOf`)
      forM_ [32, 34, 40, 42, 48, 50] \n -> unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agreed at" `isInfixOf`)
      sout `shouldNotSatisfy` ("ENCODING DEFECT" `isInfixOf`)

    -- EQUALS on records walks the fields only where they are known, which is the
    -- first constructor and no further: records seventeen levels deep that a rule
    -- returns are compared in one step, and the proof is checked at a few points.
    it "proves a comparison of two records seventeen deep that a rule returns, and checks it" $ withZ3 $ do
      Output code sout _ <- runL4InAMinute bin ["prove", deepEqualsFixture]
      code `shouldBe` ExitSuccess
      verdictOf 86 sout `shouldBe` "proved"
      sout `shouldNotSatisfy` ("too large to send to a solver" `isInfixOf`)
      unwords (rowFor 86 sout) `shouldSatisfy` ("the evaluator agreed at" `isInfixOf`)
      unwords (rowFor 86 sout) `shouldNotSatisfy` ("at 0 sample points" `isInfixOf`)

    -- Two records twenty deep are small to write down, and too large to check a
    -- proof against: both rows say so, in plain words. (The backstop on the
    -- question's size is tested above, with CONSIDERs.)
    it "stops two records nested twenty deep, whether or not they come out of a rule, for the size of their values, in plain words" $ withZ3 $ do
      Output code sout _ <- runL4InAMinute bin ["prove", wideEqualsFixture]
      code `shouldBe` ExitFailure 3
      forM_ [80, 81] \n -> do
        verdictOf n sout `shouldBe` "unknown"
        unwords (rowFor n sout) `shouldSatisfy` ("is too large for the evaluator to check a proof against" `isInfixOf`)
        unwords (rowFor n sout) `shouldNotSatisfy` (\t -> any (`isInfixOf` t) ["steps", "symbols and numbers", "too large to send"])
        -- two inputs, so not read as one type
        unwords (rowFor n sout) `shouldSatisfy` ("the smallest value of the type of each of `x` and `y` is too large" `isInfixOf`)

  describe "what the report says of a rule the safety check refuses" $ do
    it "says it in the words of a rule author, with no clause code and no name of an evaluator error" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", circularLocalsFixture]
      code `shouldBe` ExitFailure 3
      verdictOf 17 sout `shouldBe` "unknown"
      let row = unwords (rowFor 17 sout)
      row `shouldSatisfy` ("out of fragment: the local definitions of a WHERE or LET refer to each other in a circle" `isInfixOf`)
      row `shouldNotSatisfy` ("L12" `isInfixOf`)
      row `shouldNotSatisfy` ("BlackholeForced" `isInfixOf`)

    -- A local that nothing uses is never lowered and never evaluated, and was
    -- proved even when it called ENV or FETCH; the safety check now refuses the
    -- rule, as it already refused one whose unused local calls POST, and names
    -- the keyword L4 has (ENV), not the builtin behind it.
    it "refuses a rule whose unused local reads the environment or calls FETCH, naming the keyword" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", envUnusedFixture]
      code `shouldBe` ExitFailure 3
      verdictOf 23 sout `shouldBe` "unknown"
      unwords (rowFor 23 sout) `shouldSatisfy` ("out of fragment: ENV reads the environment" `isInfixOf`)
      verdictOf 24 sout `shouldBe` "unknown"
      unwords (rowFor 24 sout) `shouldSatisfy` ("out of fragment: FETCH performs I/O" `isInfixOf`)
      sout `shouldNotSatisfy` ("GETENV" `isInfixOf`)

    -- Every clause of the analysis that `l4 prove` can print, each reached
    -- through a local that nothing uses (the lowering never sees it), except L2,
    -- which is a decoration on the rule itself: fourteen rules, for L2, L5, L6
    -- (the TIME constructor), L7, L12, TERMINATES, PURE (POST, FETCH, ENV,
    -- JSONDECODE, and the ledger's RECORD and RECALL), L9 and DETERMINISTIC.
    -- The two more that the fixture holds, REFUSE (its own and a callee's), are no
    -- longer a refusal of the rule: a REFUSE is a point that is not decided, which
    -- the lowering reads (see "a REFUSE the proof reaches"), and an unused local
    -- is never read, so both claims are proved.
    -- Not here: L1, L3, L4 and TOTAL, and L6 for DATE_FROM_DMY, which the lowering
    -- encodes and the report leaves out, L8, which the checker rejects, and L11,
    -- which needs a table of constructor fields that this command does not give
    -- the analysis. A clause added to the analysis needs a rule here.
    it "says each clause it can refuse a rule by in a rule author's words, with no code, exception name or export" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", safetyClausesFixture]
      code `shouldBe` ExitFailure 3
      let expected =
            [ (124, "a square root, logarithm or inverse sine or cosine")
            , (125, "a date or time built from a value that may not make one")
            , (126, "an equality between values that hold a function")
            , (127, "refer to each other in a circle")
            , (128, "a rule that calls itself")
            , (131, "POST performs I/O")
            , (132, "FETCH performs I/O")
            , (133, "ENV reads the environment")
            , (134, "a JSON decoding")
            , (135, "reads the clock or the time zone, so its answer can differ from one day to the next")
            , (136, "RECORD/COMMIT/ATTEST writes the ledger")
            , (137, "RECALL reads the ledger")
            , (138, "a question about the ledger over a period of time")
            , (139, "the definition is decorated @nonexhaustive: its author declares the match incomplete")
            ]
          -- L1, L3 and L4 are not printed by the report; "L4" is also what a sentence
          -- calls the language, so only the codes of the clauses that are printed
          codes = "L2" : [ "L" <> show k | k <- [5 .. 12 :: Int] ]
          names = [ "TERMINATES", "PURE", "DETERMINISTIC", "TOTAL", "BlackholeForced", "UserError", "DivisionByZero"
                  , "NotAnInteger", "NonExhaustivePatterns", "EqualityOnUnsupportedType", "GETENV", "DMN", "FEEL", "artifact" ]
      forM_ expected \(n, plain) -> do
        verdictOf n sout `shouldBe` "unknown"
        let row = unwords (rowFor n sout)
        row `shouldSatisfy` (plain `isInfixOf`)
        row `shouldSatisfy` \t -> not (any (`isInfixOf` t) names) && not (any (`elem` codes) (words (map (\c -> if c `elem` ("(),:;." :: String) then ' ' else c) t)))
      -- the REFUSE and the call to a REFUSE, in a local that nothing uses
      forM_ [129, 130] \n -> verdictOf n sout `shouldBe` "proved"

    it "refuses locals that refer to each other in a circle also where they are used" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", circularLocalsFixture]
      code `shouldBe` ExitFailure 3
      verdictOf 28 sout `shouldBe` "unknown"
      unwords (rowFor 28 sout) `shouldSatisfy` ("out of fragment" `isInfixOf`)

  secondSolverSpec bin
  axeyumSpec bin
  premisesSpec bin
  datesSpec bin

-- | @--solver axeyum@ ("L4.Prove.Restate"), with stubs in Axeyum's place: what
-- it is sent, and which of its answers count. None of these runs Axeyum itself.
axeyumSpec :: FilePath -> Spec
axeyumSpec bin = describe "an experimental solver (--solver axeyum)" $ do
  let run env args = runL4WithEnv (Just env) bin ("prove" : "--solver" : "axeyum" : args)
      noted = "unsat\n; note: certificate (stub) accepted\n"
      unknownAt n (Output code sout _) = do
        code `shouldBe` ExitFailure 3
        verdictOf n sout `shouldBe` "unknown"
        sout `shouldNotSatisfy` ("ENCODING DEFECT" `isInfixOf`)

  it "sends the question restated, everyday values first, and shows what the answer rests on" $
    withStubSolvers [("l4-axeyum", Says noted 0)] \dir env -> do
      Output code sout _ <- run env [secondHoldsFixture]
      code `shouldBe` ExitSuccess
      verdictOf 6 sout `shouldBe` "proved"
      drop 1 (rowFor 6 sout) `shouldBe` ["      certificate (stub) accepted", "      asked in an equivalent form"]
      asked <- readUtf8 (dir </> "l4-axeyum.all")
      length (filter ("; restated" `isPrefixOf`) (lines asked)) `shouldBe` 2
      timesAsked dir "l4-axeyum" `shouldReturn` 2
      -- the limit is kept here, and it is told a little less
      readUtf8 (dir </> "l4-axeyum.args") `shouldReturn` "- --timeout-ms 9000 --memory-limit-mb 2048\n"
      Output _ json _ <- run env [secondHoldsFixture, "--json"]
      jsonAt ["solver"] (recordAt 6 (jsonRecords json)) `shouldBe` Aeson.String "axeyum"
      jsonAt ["solver_notes"] (recordAt 6 (jsonRecords json))
        `shouldBe` Aeson.toJSON ["certificate (stub) accepted", "asked in an equivalent form" :: T.Text]

  -- recursive-type.l4's two assertions are about a type that holds itself, which
  -- cannot be restated, so they are sent as written. Such a script may hold a
  -- term whose value SMT-LIB leaves open, and a solver that has settled on one
  -- would say unsat where another value would do: no proof may come of it.
  it "never counts unsat to a question it could not restate as a proof" $
    withStubSolvers [("l4-axeyum", Says noted 0)] \dir env -> do
      Output _ sout _ <- run env [recursiveTypeFixture]
      -- (the second fails for a year before 0, which a trial of values finds)
      map (`verdictOf` sout) [20, 22] `shouldBe` ["unknown", "refuted"]
      forM_ [20, 22] \n ->
        unwords (rowFor n sout) `shouldSatisfy` ("it said unsat, which is not counted as a proof here" `isInfixOf`)
      sout `shouldSatisfy` ("2 obligations: 0 proved, 1 refuted, 1 unknown" `isInfixOf`)
      asked <- readUtf8 (dir </> "l4-axeyum.all")
      asked `shouldNotSatisfy` ("; restated" `isInfixOf`)

  it "asks the next solver where the first said unsat to a question it could not restate" $
    withStubSolvers [("l4-axeyum", Says noted 0), ("z3", stubUnsat)] \dir env -> do
      Output _ sout _ <- run env [recursiveTypeFixture, "--solver", "z3"]
      timesAsked dir "z3" `shouldReturn` 2
      unwords (rowFor 20 sout) `shouldSatisfy` ("proved by z3 after axeyum gave no answer" `isInfixOf`)

  -- a sat without its values was an ENCODING DEFECT, which told a rule's author
  -- that a right encoding was wrong
  it "reports a sat without its values as unknown, whether or not the question was restated" $
    withStubSolvers [("l4-axeyum", Says "sat\nunsupported ; get-value: no spelling" 0)] \_ env ->
      forM_ [(recursiveTypeFixture, 20), (secondHoldsFixture, 6)] \(fixture, n) -> do
        Output _ sout _ <- run env [fixture]
        verdictOf n sout `shouldBe` "unknown"
        unwords (rowFor n sout) `shouldSatisfy` ("it said sat, but would not give the values" `isInfixOf`)

  it "does not believe an unsat from a solver that then crashed" $
    withStubSolvers [("l4-axeyum", Says noted 139)] \_ env -> do
      out@(Output _ sout _) <- run env [secondHoldsFixture]
      unknownAt 6 out
      unwords (rowFor 6 sout) `shouldSatisfy` ("exited with status 139 after printing part of an answer" `isInfixOf`)

  -- Axeyum's own command, as it was at b7cecdf420: no --version, status 3 beside
  -- an unsat (its error for the closing get-value), and no reason for an unknown
  it "reads an unsat with status 3, as Axeyum's own command gives it, found under its own name" $
    withStubSolvers [("axeyum", Says "unsat\n(error \"get-value: no model is available\")" 3)] \_ env -> do
      Output code sout _ <- run env [secondHoldsFixture]
      code `shouldBe` ExitSuccess
      verdictOf 6 sout `shouldBe` "proved"

  -- ... and it refuses a flag it does not know. So did our driver before it had this one.
  it "gives no memory limit to an Axeyum that has no flag for it, says so where it runs out, and still has its answers" $
    forM_ [["--version", "--memory-limit-mb"], ["--memory-limit-mb"]] \flags -> do
      withStubSolvers [("axeyum", Refusing flags (SaysOnStderr "(error \"out of memory\")" 101))] \dir env -> do
        out@(Output _ sout _) <- run env [secondHoldsFixture]
        unknownAt 6 out
        unwords (rowFor 6 sout) `shouldSatisfy` ("the solver ran out of memory (l4 prove gives it no limit)" `isInfixOf`)
        readUtf8 (dir </> "axeyum.args") `shouldReturn` "- --timeout-ms 9000\n"
      withStubSolvers [("axeyum", Refusing flags (Says noted 0))] \_ env -> do
        Output code sout _ <- run env [secondHoldsFixture]
        code `shouldBe` ExitSuccess
        verdictOf 6 sout `shouldBe` "proved"
        sout `shouldSatisfy` ((if "--version" `elem` flags then "Axeyum, which did not give its version" else "stub-axeyum version 0") `isInfixOf`)

  it "reports its running out of the memory it is given as unknown, naming the limit" $
    withStubSolvers [("l4-axeyum", SaysOnStderr "(error \"out of memory\")" 101)] \_ env -> do
      out@(Output _ sout _) <- run env [secondHoldsFixture]
      unknownAt 6 out
      unwords (rowFor 6 sout) `shouldSatisfy` ("the solver ran out of memory (limit 2048 MB)" `isInfixOf`)

  it "gives the reason for an unknown that comes on standard error" $
    withStubSolvers [("l4-axeyum", SaysBoth "unknown" "too hard: a reason" 0)] \_ env -> do
      out@(Output _ sout _) <- run env [secondHoldsFixture]
      unknownAt 6 out
      unwords (rowFor 6 sout) `shouldSatisfy` ("the solver said unknown: too hard: a reason" `isInfixOf`)

  it "keeps what an answer about the premises rests on apart from the proof's own" $
    withStubSolvers [("l4-axeyum", ByPosition [("whether the premises", Says "unsat\n; note: no certificate" 0)] (Says noted 0))] \_ env -> do
      Output _ sout _ <- run env [vacuousFixture]
      rowFor 14 sout `shouldSatisfy` ("      certificate (stub) accepted" `elem`)
      rowFor 14 sout `shouldSatisfy` ("      on the premises: no certificate" `elem`)
      Output _ json _ <- run env [vacuousFixture, "--json"]
      let r14 = recordAt 14 (jsonRecords json)
      jsonAt ["solver_notes"] r14 `shouldBe` Aeson.toJSON ["certificate (stub) accepted", "asked in an equivalent form" :: T.Text]
      jsonAt ["premises", "solver_notes"] r14 `shouldBe` Aeson.toJSON ["no certificate", "asked in an equivalent form" :: T.Text]

  it "says how to provide it where there is none, and refuses an AXEYUM_EXE that is not there" $
    withStubSolvers [("z3", stubUnsat)] \_ env -> do
      Output code _ serr <- run env [secondHoldsFixture]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("no axeyum was found: set AXEYUM_EXE or put l4-axeyum on PATH" `isInfixOf`)
      Output code' _ serr' <- run (("AXEYUM_EXE", "/nonexistent/axeyum") : env) [secondHoldsFixture]
      code' `shouldBe` ExitFailure 1
      serr' `shouldSatisfy` ("AXEYUM_EXE is set to /nonexistent/axeyum, which does not exist" `isInfixOf`)
      -- and it is nothing to a run that does not name Axeyum
      Output code'' _ _ <- runL4WithEnv (Just (("AXEYUM_EXE", "/nonexistent/axeyum") : env)) bin ["prove", secondHoldsFixture]
      code'' `shouldBe` ExitSuccess

  it "--emit-smt writes the question as the record's hash has it, and beside it what axeyum is sent" $
    withStubSolvers [("l4-axeyum", Says noted 0)] \dir env -> do
      let out = dir </> "scripts"
          sha file = Aeson.String . T.pack . show . (hash :: BS.ByteString -> Digest SHA256) <$> BS.readFile (out </> file)
      Output code sout _ <- run env [secondHoldsFixture, "--emit-smt", out]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("1 obligation script(s) written, and 2 restated for axeyum; no solver was run" `isInfixOf`)
      listDirectory out >>= (`shouldBe` ["second-holds-6-1-axeyum-everyday.smt2", "second-holds-6-1-axeyum-whole.smt2", "second-holds-6-1.smt2"]) . sort
      Output _ json _ <- run env [secondHoldsFixture, "--json"]
      sha "second-holds-6-1.smt2" >>= (jsonAt ["smt_sha256"] (recordAt 6 (jsonRecords json)) `shouldBe`)
      -- the last script sent is the one written
      sent <- readUtf8 (dir </> "l4-axeyum.in")
      readUtf8 (out </> "second-holds-6-1-axeyum-whole.smt2") `shouldReturn` sent

  -- the four claims that hold, each true by a different fact about whole numbers, and the four that do not
  it "is asked about rounding on both sides of zero, as z3 is" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", roundingFixture]
    code `shouldBe` ExitFailure 2
    map (`verdictOf` sout) [28, 34, 40, 46] `shouldBe` replicate 4 "proved"
    map (`verdictOf` sout) [31, 37, 43, 49] `shouldBe` replicate 4 "refuted"

  -- a counterexample to the wider question may be none of the rule's
  it "takes a proof from the wider question, and never a counterexample" $ do
    let answers wider = withStubSolvers [("l4-axeyum", ByPosition [("; widened", wider)] (SaysBoth "unknown" "too hard" 0))]
    answers (Says "unsat" 0) \_ env -> do
      Output _ sout _ <- run env [roundingFixture]
      verdictOf 28 sout `shouldBe` "proved"
      unwords (rowFor 28 sout) `shouldSatisfy` ("asked in a wider form, which lets a whole number be a fraction" `isInfixOf`)
    answers (Says "sat\n((l4x0 1.0))" 0) \_ env -> do
      Output _ sout _ <- run env [roundingFixture]
      verdictOf 28 sout `shouldBe` "unknown"
      sout `shouldSatisfy` ("8 obligations: 0 proved, " `isInfixOf`)
      -- what is refuted here is so by a trial of values
      length (filter ("found by trying values, not by a solver" `isInfixOf`) (lines sout))
        `shouldBe` length (filter ("  refuted  " `isPrefixOf`) (lines sout))

  -- The restatement is an equivalence, and the everyday question a part of it:
  -- z3 must not say sat to one form of a question and unsat to the other. The
  -- wider question holds this one: its unsat must be this one's too.
  describe "the restated questions, by z3" $
    forM_ [("numbers", numbersFixture), ("records", recordsFixture), ("whole numbers", integersFixture), ("choices", sampleOptionsFixture), ("divisions", raisesFixture), ("rounding", roundingFixture), ("a rebate that rounds", rebateFixedFixture), ("dates", datesOrderFixture), ("the calendar", datesCalendarFixture), ("large months", datesBigMonthFixture), ("MAYBE", maybeSamplesFixture), ("premises", vacuousFixture)] \(what, fixture) ->
      it ("have the answers of the questions as written: " <> what) $ withZ3 $
        withSystemTempDirectory "l4-prove-restated" \dir -> do
          Output code _ _ <- runL4 bin ["prove", "--solver", "axeyum", fixture, "--emit-smt", dir]
          code `shouldBe` ExitSuccess
          files <- listDirectory dir
          let ending = "-axeyum-whole.smt2"
              restated = [ take (length f - length ending) f | f <- sort files, ending `isSuffixOf` f ]
          restated `shouldNotBe` []
          forM_ restated \f -> do
            original <- answerOf (dir </> f <> ".smt2")
            whole <- answerOf (dir </> f <> ending)
            everyday <- answerOf (dir </> f <> "-axeyum-everyday.smt2")
            (f, sort [original, whole]) `shouldNotBe` (f, ["sat", "unsat"])
            (f, original, everyday) `shouldNotBe` (f, "unsat", "sat")
            -- there is a wider question only where there is a whole number
            let wider = dir </> f <> "-axeyum-wider.smt2"
            there <- doesFileExist wider
            when there $ do
              answer <- answerOf wider
              (f, original, answer) `shouldNotBe` (f, "sat", "unsat")
 where
  answerOf file = do
    configured <- lookupEnv "Z3_EXE"
    z3 <- case configured of
      Just p | not (null p) -> pure p
      _ -> fromMaybe "z3" <$> findExecutable "z3"
    (_, out, _) <- readProcessWithExitCode z3 ["-smt2", "-T:5", file] ""
    pure (takeWhile (/= '\n') out)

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
  let run env args = runL4WithEnv (Just env) bin ("prove" : args)
      unknownReply = Says "unknown\n((l4_x 0.0) (l4.defined true) (l4.goal true))" 0
      unsatReply = Says "unsat\n(error \"cannot get value unless after a SAT or UNKNOWN response.\")" 0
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
      sout `shouldSatisfy` ("second solver: stub-cvc5 version 0, asked where z3 gave no answer: 1 obligation" `isInfixOf`)
      -- the same bytes, and the same as --emit-smt writes (R-V6)
      z3In <- readUtf8 (dir </> "z3.in")
      cvc5In <- readUtf8 (dir </> "cvc5.in")
      cvc5In `shouldBe` z3In
      withSystemTempDirectory "l4-prove-smt" \out -> do
        Output emitCode _ _ <- run env [secondHoldsFixture, "--emit-smt", out]
        emitCode `shouldBe` ExitSuccess
        emitted <- readUtf8 (out </> "second-holds-6-1.smt2")
        cvc5In `shouldBe` emitted
      -- cvc5 reads the script on standard input, told its language (z3's
      -- `-smt2 -in` would be refused), and told to print each model value
      -- in full: otherwise it abbreviates a repeated part with `let`, which
      -- the model reader does not read (see "with the real cvc5" below)
      readUtf8 (dir </> "cvc5.args") `shouldReturn` "--lang=smt2 --dag-thresh=0 --tlimit=12000\n"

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

  -- R-V5 holds whichever solver answered: a counterexample is reported only
  -- once the evaluator, run at cvc5's values, agrees.
  it "reads a counterexample in cvc5's model format and replays it through the evaluator" $
    withStubSolvers [("z3", unknownReply), ("cvc5", cvc5Refutes)] \_ env -> do
      Output code sout _ <- run env [secondFailsFixture]
      code `shouldBe` ExitFailure 2
      verdictOf 6 sout `shouldBe` "refuted"
      unwords (rowFor 6 sout) `shouldSatisfy` ("counterexample: x = -1 DIVIDED BY 3" `isInfixOf`)
      unwords (rowFor 6 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)
      unwords (rowFor 6 sout) `shouldSatisfy` ("refuted by cvc5 after z3 gave no answer" `isInfixOf`)

  it "reports a cvc5 model the evaluator rejects as an ENCODING DEFECT, naming cvc5, and exits 4" $
    withStubSolvers [("z3", unknownReply), ("cvc5", cvc5Wrong)] \_ env -> do
      Output code sout _ <- run env [secondFailsFixture]
      code `shouldBe` ExitFailure 4
      verdictOf 6 sout `shouldBe` "ENCODING"
      unwords (rowFor 6 sout) `shouldSatisfy` ("but the evaluator says it holds there" `isInfixOf`)
      unwords (rowFor 6 sout) `shouldSatisfy` ("answered by cvc5 after z3 gave no answer" `isInfixOf`)

  -- ... and a proof only once the evaluator says TRUE at every sample point.
  -- second-fails.l4 is FALSE below zero, so a cvc5 that says unsat is wrong.
  it "checks cvc5's proof at the sample points, as z3's, and reports a wrong one as an ENCODING DEFECT" $
    withStubSolvers [("z3", unknownReply), ("cvc5", unsatReply)] \_ env -> do
      Output code sout _ <- run env [secondFailsFixture]
      code `shouldBe` ExitFailure 4
      verdictOf 6 sout `shouldBe` "ENCODING"
      unwords (rowFor 6 sout) `shouldSatisfy` ("the solver proved it, but at" `isInfixOf`)
      unwords (rowFor 6 sout) `shouldSatisfy` ("answered by cvc5 after z3 gave no answer" `isInfixOf`)

  -- Where no solver settles it, the sample points are tried without one. The
  -- evaluator decides at each, so what is refuted is refuted, whoever proposed
  -- the point; and nothing is ever proved this way.
  it "tries values of its own where no solver answers, and says that the counterexample came from there" $
    withStubSolvers [("z3", unknownReply), ("cvc5", Says "" 134)] \_ env -> do
      Output code sout _ <- run env [trialFixture]
      code `shouldBe` ExitFailure 2
      map (`verdictOf` sout) [18, 20, 26, 28, 33] `shouldBe` ["refuted", "unknown", "unknown", "refuted", "refuted"]
      let row = unwords (rowFor 18 sout)
      row `shouldSatisfy` ("found by trying values, not by a solver; the evaluator says that the assertion is FALSE there" `isInfixOf`)
      row `shouldSatisfy` ("z3 gave no answer: the solver said unknown" `isInfixOf`)
      row `shouldSatisfy` ("cvc5 gave no answer: the solver exited with status 134 and printed nothing" `isInfixOf`)
      row `shouldNotSatisfy` ("refuted by" `isInfixOf`)
      unwords (rowFor 33 sout) `shouldSatisfy` ("the evaluator says that the assertion raises there: " `isInfixOf`)
      Output _ json _ <- run env [trialFixture, "--json"]
      let r18 = recordAt 18 (jsonRecords json)
      jsonAt ["solver"] r18 `shouldBe` Aeson.Null
      jsonAt ["witness"] r18 `shouldNotBe` Aeson.Null
      jsonAt ["reason"] (recordAt 20 (jsonRecords json)) `shouldBe` Aeson.String "the solver said unknown; likely cause: a product of two non-constant terms"

  it "tries them too where a solver said sat and its values cannot be read" $
    withStubSolvers [("z3", Says "sat\n((|l4_x| (root-obj (+ (^ x 2) (- 2)) 1)) (|l4.defined| true) (|l4.goal| false))" 0)] \_ env -> do
      Output code sout _ <- run env [secondFailsFixture]
      code `shouldBe` ExitFailure 2
      unwords (rowFor 6 sout) `shouldSatisfy` ("found by trying values, not by a solver" `isInfixOf`)
      unwords (rowFor 6 sout) `shouldSatisfy` ("z3 did not settle it: it said sat, but " `isInfixOf`)
      Output _ json _ <- run env [secondFailsFixture, "--json"]
      case jsonAt ["no_answer"] (recordAt 6 (jsonRecords json)) of
        Aeson.Array v | [one] <- toList v -> jsonAt ["solver"] one `shouldBe` Aeson.String "z3"
        other -> expectationFailure ("no_answer is " <> show other)

  -- (it counted as one that the second solver was asked about)
  it "does not count an assertion that a solver said sat to among those it gave no answer to" $
    withStubSolvers [("z3", Says "sat\n((|l4_x| (root-obj (+ (^ x 2) (- 2)) 1)) (|l4.defined| true) (|l4.goal| false))" 0)] \_ env -> do
      Output _ sout _ <- run env [secondFailsFixture]
      sout `shouldSatisfy` (not . ("not retried" `isInfixOf`))

  -- a limit on the evaluator stops the run where an evaluation of the file's own
  -- goes past it, and a trial is none of those
  it "ends a trial that goes past a limit of the evaluator, and not the run" $
    withStubSolvers [("z3", ByPosition [("trial-limit.l4:54:", unknownReply)] unsatReply)] \_ env -> do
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

  -- A question that no solver settles whole is asked in parts ("L4.Prove.Apart"):
  -- the claim, whether each rule it reads always gives a value, and whether
  -- anything else fails. The stand-in here gives no answer to a question as a
  -- whole, and hands each part to z3.
  describe "an assertion asked in parts" do
    let inParts whole = ByPosition [("the negation of the #ASSERT", unknownReply), ("whether the premises", unknownReply)] whole
        withParts act = withZ3 do
          z3 <- lookupEnv "Z3_EXE" >>= maybe (findExecutable "z3") (pure . Just) >>= maybe (fail "no z3") makeAbsolute
          withStubSolvers [("z3", inParts (HandsTo z3))] act
    it "is proved where the claim is, and that all it reads exists" $ withParts \_ env -> do
      Output _ sout _ <- run env [partsFixture]
      map (`verdictOf` sout) [10, 12] `shouldBe` ["proved", "refuted"]
      unwords (rowFor 10 sout) `shouldSatisfy` ("asked in parts (" `isInfixOf`)
      unwords (rowFor 10 sout) `shouldSatisfy` ("since it was not settled whole: the solver said unknown" `isInfixOf`)
      Output _ json _ <- run env [partsFixture, "--json"]
      let r10 = recordAt 10 (jsonRecords json)
      jsonAt ["solver"] r10 `shouldBe` Aeson.String "z3"
      jsonAt ["no_answer"] r10 `shouldBe` Aeson.toJSON ([] :: [T.Text])
      case jsonAt ["parts"] r10 of
        Aeson.Array ps -> do
          map (jsonAt ["proved"]) (toList ps) `shouldSatisfy` all (== Aeson.Bool True)
          map (jsonAt ["about"]) (toList ps) `shouldSatisfy` elem (Aeson.String "`add months` gives a value for every input of its types")
        other -> expectationFailure ("parts is " <> show other)
      jsonAt ["parts"] (recordAt 12 (jsonRecords json)) `shouldBe` Aeson.Null
    -- "for every input" is of what the rule reads without being handed it too, a
    -- section GIVEN, and of a record whose month is 13: neither rule is said to
    -- give a date, and the assertions that do not say the month is one are false
    it "says of no rule that it always gives a value where an input that it is not handed, or a record, may stop it" $
      withParts \_ env -> do
        Output _ sout _ <- run env [partsFixture]
        map (`verdictOf` sout) [21, 23, 43, 44] `shouldBe` ["refuted", "proved", "refuted", "proved"]
        Output _ json _ <- run env [partsFixture, "--json"]
        let saysOf n = case jsonAt ["parts"] (recordAt n (jsonRecords json)) of
              Aeson.Array ps -> [ t | q <- toList ps, Aeson.String t <- [jsonAt ["about"] q] ]
              _ -> []
        saysOf 23 `shouldBe` ["the claim holds wherever every value that it reads exists", "nothing else in the assertion fails to give one"]
        saysOf 44 `shouldSatisfy` notElem "`the day it starts` gives a value for every input of its types"
        saysOf 44 `shouldSatisfy` elem "`add months` gives a value for every input of its types"
    it "is proved of a rule that fails somewhere and is not read there, and says only what was proved" $ withParts \_ env -> do
      Output _ json _ <- run env [partsFixture, "--json"]
      forM_ [86, 88] \n -> do
        let r = recordAt n (jsonRecords json)
        (n, jsonAt ["verdict"] r) `shouldBe` (n, Aeson.String "proved")
        case jsonAt ["parts"] r of
          Aeson.Array ps -> map (jsonAt ["proved"]) (toList ps) `shouldSatisfy` (\vs -> not (null vs) && all (== Aeson.Bool True) vs)
          other -> expectationFailure ("parts is " <> show other)
    it "is not proved of a library that lets a 30 February through, and names the rule that does" $ withParts \_ env -> do
      Output code sout _ <- run env [partsFixture]
      code `shouldBe` ExitFailure 2
      verdictOf 65 sout `shouldBe` "unknown"
      unwords (rowFor 65 sout) `shouldSatisfy`
        ("it is open whether they all do (`add months, as if February had 30 days`)" `isInfixOf`)
    -- half a proof is none: not in the report, in --json, or in the exit status
    it "is unknown where only the claim is proved, wherever that is read" $
      withStubSolvers [("z3", inParts (ByPosition [("whether the claim holds", unsatReply)] unknownReply))] \_ env -> do
        Output code sout _ <- run env [secondPartsFixture]
        code `shouldBe` ExitFailure 3
        verdictOf 9 sout `shouldBe` "unknown"
        unwords (rowFor 9 sout) `shouldSatisfy` ("z3 settled one half: the claim holds wherever every value that it reads exists, but it is open whether they all do" `isInfixOf`)
        sout `shouldSatisfy` ("0 proved, 0 refuted, 1 unknown" `isInfixOf`)
        Output code' json _ <- run env [secondPartsFixture, "--json"]
        code' `shouldBe` ExitFailure 3
        let r9 = recordAt 9 (jsonRecords json)
        jsonAt ["verdict"] r9 `shouldBe` Aeson.String "unknown"
        jsonAt ["solver"] r9 `shouldBe` Aeson.Null
    it "is unknown where only the other half is" $
      withStubSolvers [("z3", inParts (ByPosition [("whether the claim holds", unknownReply)] unsatReply))] \dir env -> do
        Output _ sout _ <- run env [secondPartsFixture]
        verdictOf 9 sout `shouldBe` "unknown"
        unwords (rowFor 9 sout) `shouldSatisfy` (not . ("asked in parts" `isInfixOf`))
        -- the claim is asked first, and nothing after it
        timesAsked dir "z3" `shouldReturn` 2
    -- it says sat to the question about everyday values, without them, and then
    -- that every part is so: one of the two is wrong
    it "is not proved by a solver that said something else of the whole" $
      withStubSolvers [("l4-axeyum", ByPosition [("asked only of everyday values", Says "sat\nunsupported" 0), ("the negation of the #ASSERT", unknownReply)] unsatReply)] \_ env -> do
        Output code sout _ <- run env [secondPartsFixture, "--solver", "axeyum"]
        code `shouldBe` ExitFailure 3
        unwords (rowFor 9 sout) `shouldSatisfy` ("it said sat to the question asked of everyday values only, but would not give the values" `isInfixOf`)
    it "says that the solver's answer to a part could not be relied on" $
      withStubSolvers [("z3", inParts (Says "(error \"line 3: unknown constant\")\nunsat" 1))] \_ env -> do
        Output code sout _ <- run env [secondPartsFixture]
        code `shouldBe` ExitFailure 3
        unwords (rowFor 9 sout) `shouldSatisfy` ("asked in parts, z3 gave an answer that cannot be relied on: could not read its output" `isInfixOf`)
    it "is checked by the evaluator as any proof is" $
      withStubSolvers [("z3", inParts unsatReply)] \_ env -> do
        Output code sout _ <- run env [partsFixture]
        code `shouldBe` ExitFailure 2
        -- proved in every part, by a stand-in that says so of everything: what a
        -- trial of values refutes was refuted before it was asked
        map (`verdictOf` sout) [12, 21, 43] `shouldBe` ["refuted", "refuted", "refuted"]
        unwords (rowFor 10 sout) `shouldSatisfy` ("the evaluator agreed at" `isInfixOf`)
    it "is written by --emit-smt as it would be asked" $
      withSystemTempDirectory "l4-prove-parts" \dir -> do
        Output code sout _ <- runL4 bin ["prove", secondPartsFixture, "--emit-smt", dir]
        code `shouldBe` ExitSuccess
        files <- sort <$> listDirectory (dir </> "parts")
        take 2 files `shouldBe` ["parts-half-9-1-01.smt2", "parts-half-9-1-02.smt2"]
        claim <- readUtf8 (dir </> "parts" </> "parts-half-9-1-01.smt2")
        claim `shouldSatisfy` ("; l4 prove: whether the claim holds wherever every value that it reads exists" `isPrefixOf`)
        sout `shouldSatisfy` ("script(s) written under parts/" `isInfixOf`)

  -- An answer that still leaves the verdict unknown is not "answered": the
  -- row says what cvc5 said, and the line above it why that is not a verdict.
  it "says what cvc5 answered when its answer still leaves the assertion unknown" $
    withStubSolvers
      [ ("z3", unknownReply)
      , ("cvc5", Says "sat\n((l4_x (root-obj (+ (^ x 2) (- 2)) 1)) (l4.defined true) (l4.goal false))" 0) ] \_ env -> do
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
      take 1 (drop 1 (rowFor 6 sout)) `shouldBe` ["      the solver said unknown"]
      unwords (rowFor 6 sout) `shouldSatisfy` ("cvc5, asked next, gave no answer either: timeout after 1s" `isInfixOf`)
      wasAsked dir "cvc5" `shouldReturn` True

  -- Installing cvc5 must not turn an unknown into a failure of cvc5's own:
  -- only a disagreement with the evaluator (above) is a defect.
  it "counts output from cvc5 that it cannot read as no answer, not as an ENCODING DEFECT" $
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
      drop 1 (rowFor 6 sout) `shouldBe` ["      the solver said unknown"]
      sout `shouldSatisfy` ("second solver: none found (set CVC5_EXE or put cvc5 on PATH), so 1 obligation z3 gave no answer to was not retried" `isInfixOf`)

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
      sout `shouldSatisfy` ("second solver: stub-cvc5 version 0, asked where z3 gave no answer: 2 obligations" `isInfixOf`)
      timesAsked dir "z3" `shouldReturn` 3
      timesAsked dir "cvc5" `shouldReturn` 2
      timesStarted dir "cvc5" `shouldReturn` 1

  it "without cvc5, counts in one line every obligation z3 gave no answer to" $
    withStubSolvers [("z3", ByPosition [("second-mixed.l4:7:", unsatReply)] unknownReply)] \_ env -> do
      Output code sout _ <- run env [secondMixedFixture]
      code `shouldBe` ExitFailure 3
      map (`verdictOf` sout) [6, 7, 8] `shouldBe` ["unknown", "proved", "unknown"]
      drop 1 (rowFor 6 sout) `shouldBe` ["      the solver said unknown"]
      sout `shouldSatisfy` ("second solver: none found (set CVC5_EXE or put cvc5 on PATH), so 2 obligations z3 gave no answer to were not retried" `isInfixOf`)
      length (filter ("second solver" `isPrefixOf`) (lines sout)) `shouldBe` 1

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
  -- cannot read is an ENCODING DEFECT, and cvc5 is not asked. A z3 that cannot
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

  it "reports a z3 that crashes with no output and no cvc5 to ask as unknown, not as an ENCODING DEFECT" $
    withStubSolvers [("z3", Says "" 139)] \_ env -> do
      Output code sout _ <- run env [secondHoldsFixture]
      code `shouldBe` ExitFailure 3
      verdictOf 6 sout `shouldBe` "unknown"
      unwords (rowFor 6 sout) `shouldSatisfy` ("the solver exited with status 139 and printed nothing" `isInfixOf`)
      sout `shouldNotSatisfy` ("ENCODING DEFECT" `isInfixOf`)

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
          sout `shouldNotSatisfy` ("ENCODING DEFECT" `isInfixOf`)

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

  -- legalese/l4-ide#1275. What works is a program the stub started, as where @Z3_EXE@ names a
  -- script. The file has three assertions: when l4 is ended at the first, it must not start a
  -- solver on the second. So the process ids are read again once l4 has ended.
  describe "is stopped, with whatever it started, when l4 ends" $ do
    let endedBy what (l4Itself :: [String] -> CreateProcess) stubborn seconds end expected = it what $
          withStubSolvers [("z3", HangsWith stubborn)] \dir env -> do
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
      readUtf8 (dir </> "z3.args") `shouldReturn` "-smt2 -in -memory:2048 -T:12\n"

  -- The language server read Z3_MEMORY_MB first, and the commands since they
  -- start a solver as it does ("LSP.L4.Analysis.Solver").
  it "gives z3 the memory that Z3_MEMORY_MB says, and names that limit" $
    withStubSolvers [("z3", SaysOnStderr "(error \"out of memory\")" 101)] \dir env -> do
      Output code sout _ <- run (("Z3_MEMORY_MB", "512") : env) [secondHoldsFixture]
      code `shouldBe` ExitFailure 3
      unwords (rowFor 6 sout) `shouldSatisfy` ("the solver ran out of memory (limit 512 MB)" `isInfixOf`)
      readUtf8 (dir </> "z3.args") `shouldReturn` "-smt2 -in -memory:512 -T:12\n"

  it "stops where Z3_MEMORY_MB is no number of megabytes, and asks no solver" $
    withStubSolvers [("z3", unsatReply)] \dir env ->
      forM_ ["0", "-1", "2g", "99999999"] \bad -> do
        Output code _ serr <- run (("Z3_MEMORY_MB", bad) : env) [secondHoldsFixture]
        (bad, code) `shouldBe` (bad, ExitFailure 1)
        serr `shouldSatisfy` (("Z3_MEMORY_MB is set to " <> bad <> ", which is not a whole number of megabytes from 1 to 1048576") `isInfixOf`)
        wasAsked dir "z3" `shouldReturn` False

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
      readUtf8 (dir </> "cvc5.args") `shouldReturn` "--lang=smt2 --dag-thresh=0 --tlimit=12000\n"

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
        sout `shouldNotSatisfy` ("ENCODING DEFECT" `isInfixOf`)

    it "reads a cvc5 that exits 0 and prints nothing as no answer, not as a defect" $
      asSecond (Says "" 0) \(Output code sout _) -> do
        code `shouldBe` ExitFailure 3
        verdictOf 6 sout `shouldBe` "unknown"
        sout `shouldNotSatisfy` ("ENCODING DEFECT" `isInfixOf`)

  it "reads z3 strictly as the first solver: unsat followed by output it cannot read is an ENCODING DEFECT" $
    withStubSolvers [("z3", Says "unsat\n(error \"this line is cut off" 0), ("cvc5", unsatReply)] \dir env -> do
      Output code sout _ <- run env [secondHoldsFixture]
      code `shouldBe` ExitFailure 4
      verdictOf 6 sout `shouldBe` "ENCODING"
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

  -- Discovery mirrors z3's (R-V6): CVC5_EXE first, and a configured path that
  -- does not exist is a hard failure; then cvc5 on PATH.
  it "fails with a named reason when CVC5_EXE names a file that does not exist" $
    withStubSolvers [("z3", unsatReply)] \_ env -> do
      Output code _ serr <- run (("CVC5_EXE", "/nonexistent/cvc5") : env) [secondHoldsFixture]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("CVC5_EXE is set to /nonexistent/cvc5, which does not exist" `isInfixOf`)

  it "finds cvc5 through CVC5_EXE" $
    -- named so that a PATH lookup for `cvc5` cannot find it
    withStubSolvers [("z3", unknownReply), ("my-cvc5", unsatReply)] \dir env -> do
      Output code sout _ <- run (("CVC5_EXE", dir </> "bin" </> "my-cvc5") : env) [secondHoldsFixture]
      code `shouldBe` ExitSuccess
      verdictOf 6 sout `shouldBe` "proved"
      sout `shouldSatisfy` ("second solver: stub-my-cvc5 version 0" `isInfixOf`)

  it "prefers CVC5_EXE to a cvc5 on PATH" $
    withStubSolvers [("z3", unknownReply), ("cvc5", unknownReply), ("my-cvc5", unsatReply)] \dir env -> do
      Output code sout _ <- run (("CVC5_EXE", dir </> "bin" </> "my-cvc5") : env) [secondHoldsFixture]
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
      drop 1 (rowFor 6 sout) `shouldBe` ["      the solver said unknown"]
      sout `shouldSatisfy` ("second solver: none (could not run " `isInfixOf`)
      sout `shouldSatisfy` ("so 1 obligation z3 gave no answer to was not retried" `isInfixOf`)

  -- --solver chooses the solvers and their order.
  it "--solver z3 asks z3 alone, as before there was a second solver" $
    withStubSolvers [("z3", unknownReply), ("cvc5", unsatReply)] \dir env -> do
      Output code sout _ <- run env [secondHoldsFixture, "--solver", "z3"]
      code `shouldBe` ExitFailure 3
      verdictOf 6 sout `shouldBe` "unknown"
      drop 1 (rowFor 6 sout) `shouldBe` ["      the solver said unknown"]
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
      sout `shouldSatisfy` ("second solver: stub-z3 version 0, asked where cvc5 gave no answer: 1 obligation" `isInfixOf`)

  -- How strictly a reply is read goes by the order the solvers are asked
  -- in, not by which solver it is: the first one's output that cannot be
  -- read is an encoding defect, as z3's always was; a later one's is no
  -- answer.
  it "reads the first solver asked strictly, whichever it is: --solver cvc5 output it cannot read is an ENCODING DEFECT" $
    withStubSolvers [("cvc5", Says "(error \"Parse Error: <stdin>:2.12: Symbol 'q' not declared as a variable\")" 1)] \_ env -> do
      Output code sout _ <- run env [secondHoldsFixture, "--solver", "cvc5"]
      code `shouldBe` ExitFailure 4
      verdictOf 6 sout `shouldBe` "ENCODING"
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

  it "--solver refuses a solver it does not know, naming the three it does" $
    withStubSolvers [("z3", unsatReply)] \_ env -> do
      Output code _ serr <- run env [secondHoldsFixture, "--solver", "yices"]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("the solvers are z3, cvc5 and axeyum" `isInfixOf`)

  it "--solver refuses a solver named twice" $
    withStubSolvers [("z3", unsatReply)] \_ env -> do
      Output code _ serr <- run env [secondHoldsFixture, "--solver", "z3", "--solver", "z3"]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("--solver z3 is given twice" `isInfixOf`)

  -- With the real solvers. Each is PENDING where cvc5 is not installed, which
  -- includes CI today (pr-checks.yml installs z3 only).
  describe "with the real cvc5" $ do
    it "proves the issue's FLOOR-of-a-product monotonicity claim with cvc5 alone" $ withCvc5 $ do
      Output code sout _ <- runL4 bin ["prove", floorMonotoneFixture, "--solver", "cvc5", "--timeout", "30"]
      code `shouldBe` ExitSuccess
      verdictOf 16 sout `shouldBe` "proved"
      sout `shouldSatisfy` ("solver: " `isInfixOf`)

    it "proves it by default, cvc5 answering where z3 gives no answer" $ withZ3 $ withCvc5 $ do
      Output code sout _ <- runL4 bin ["prove", floorMonotoneFixture, "--timeout", "5"]
      code `shouldBe` ExitSuccess
      verdictOf 16 sout `shouldBe` "proved"
      if "proved by cvc5 after z3 gave no answer" `isInfixOf` unwords (rowFor 16 sout)
        then pure ()
        else pendingWith "z3 proved it on its own within 5 s, so the second solver was not exercised"

    it "reads cvc5's own model for a counterexample that is not a whole number" $ withCvc5 $ do
      Output code sout _ <- runL4 bin ["prove", exactFixture, "--solver", "cvc5"]
      code `shouldBe` ExitFailure 2
      unwords (rowFor 6 sout) `shouldSatisfy` ("counterexample: x = 4 DIVIDED BY 3" `isInfixOf`)
      unwords (rowFor 6 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

    -- cvc5 abbreviates a part repeated in a model value with `let` unless it
    -- is told not to, and the model reader reads only constructors, numbers
    -- and truth values: this counterexample's two fields hold equal records.
    it "reads cvc5's own model for a record whose two fields hold equal values" $ withCvc5 $ do
      Output code sout _ <- runL4 bin ["prove", twinModelFixture, "--solver", "cvc5"]
      code `shouldBe` ExitFailure 2
      verdictOf 16 sout `shouldBe` "refuted"
      unwords (rowFor 16 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

    it "reads cvc5's own model for a negative counterexample" $ withCvc5 $ do
      Output code sout _ <- runL4 bin ["prove", secondFailsFixture, "--solver", "cvc5"]
      code `shouldBe` ExitFailure 2
      verdictOf 6 sout `shouldBe` "refuted"
      unwords (rowFor 6 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

    -- The emitted scripts are portable (R-V6): cvc5 reaches z3's verdicts.
    it "reaches z3's verdicts on the NUMBER and record fixtures" $ withCvc5 $ do
      Output _ numbers _ <- runL4 bin ["prove", numbersFixture, "--solver", "cvc5"]
      map (`verdictOf` numbers) [12, 15, 18, 22, 25, 28]
        `shouldBe` ["proved", "proved", "proved", "refuted", "refuted", "decided"]
      Output _ records _ <- runL4 bin ["prove", recordsFixture, "--solver", "cvc5"]
      map (`verdictOf` records) [19, 22] `shouldBe` ["proved", "refuted"]

    -- Every one of these scripts tests for a constructor, which cvc5 1.1.2
    -- reads only when the tester names it bare (measured 2026-12-03).
    it "reaches z3's verdicts on a field read and on spelled choice names" $ withCvc5 $ do
      Output _ fieldRead _ <- runL4 bin ["prove", fieldReadFixture, "--solver", "cvc5"]
      verdictOf 12 fieldRead `shouldBe` "refuted"
      Output _ names _ <- runL4 bin ["prove", ctorNamesFixture, "--solver", "cvc5"]
      map (`verdictOf` names) [34, 38] `shouldBe` ["proved", "refuted"]
      unwords (rowFor 38 names) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

-- | An implication whose premises no input satisfies holds everywhere, and a
-- sample point where the premises fail checks nothing: the row must not say
-- the evaluator agreed with a conclusion it was never asked about. And
-- @--json@, whose records carry what the spot check found. vacuous.l4 has its
-- #ASSERTs on lines 14, 17, 20, 23, 26 and 29; json.l4 on lines 15, 18, 21,
-- 24, 27, 30 and 33.
premisesSpec :: FilePath -> Spec
premisesSpec bin = do
  describe "the premises of an implication" $ do
    it "marks a proof vacuous when no input satisfies the premises, and still exits 0" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", vacuousFixture]
      code `shouldBe` ExitSuccess
      map (`verdictOf` sout) [14, 17, 20, 23, 26] `shouldBe` replicate 5 "proved"
      forM_ [14, 17] \n -> do
        unwords (rowFor n sout) `shouldSatisfy` ("(vacuous: no input satisfies the premises, z3 found;" `isInfixOf`)
        unwords (rowFor n sout) `shouldNotSatisfy` ("the evaluator agreed" `isInfixOf`)
      sout `shouldSatisfy` ("1 decided by evaluation (1 vacuous), not re-proved; 5 obligations: 5 proved (2 vacuous), 0 refuted" `isInfixOf`)

    it "marks an assertion the evaluator found TRUE vacuous when its premises are FALSE" $ withZ3 $ do
      Output _ sout _ <- runL4 bin ["prove", vacuousFixture]
      verdictOf 29 sout `shouldBe` "decided"
      unwords (rowFor 29 sout) `shouldSatisfy` ("by evaluation: assertion satisfied, vacuously: its premises are FALSE" `isInfixOf`)

    it "says at how many sample points the premises held, when they held at some" $ withZ3 $ do
      Output _ sout _ <- runL4 bin ["prove", vacuousFixture]
      unwords (rowFor 20 sout) `shouldSatisfy` ("the evaluator agreed at " `isInfixOf`)
      unwords (rowFor 20 sout) `shouldSatisfy` (" of them where the premises hold" `isInfixOf`)

    it "checks the claim at the solver's point when satisfiable premises held at no sample point" $ withZ3 $ do
      Output _ sout _ <- runL4 bin ["prove", vacuousFixture]
      let row = unwords (rowFor 23 sout)
      row `shouldSatisfy` ("the spot check reached no point where the premises hold" `isInfixOf`)
      row `shouldSatisfy` ("z3 found one that does, at age = 1 DIVIDED BY 15, and the evaluator agreed there" `isInfixOf`)
      row `shouldSatisfy` ("checked at one point where the premises hold" `isInfixOf`)

    it "reads only the outermost form of an assertion for premises" $ withZ3 $ do
      Output _ sout _ <- runL4 bin ["prove", vacuousFixture]
      unwords (rowFor 26 sout) `shouldSatisfy` ("the evaluator agreed at " `isInfixOf`)
      unwords (rowFor 26 sout) `shouldNotSatisfy` ("where the premises hold" `isInfixOf`)
      unwords (rowFor 26 sout) `shouldNotSatisfy` ("(vacuous:" `isInfixOf`)

    it "says it is not known whether the premises can hold when no solver answers that question" $
      withStubSolvers [("z3", ByPosition [("whether the premises", Says "unknown" 0)] stubUnsat)] \dir env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", vacuousFixture]
        code `shouldBe` ExitSuccess
        let row = unwords (rowFor 14 sout)
        row `shouldSatisfy` ("the spot check reached no point where the premises hold" `isInfixOf`)
        row `shouldSatisfy` ("whether any input does is not known: z3 gave no answer" `isInfixOf`)
        row `shouldNotSatisfy` ("(vacuous:" `isInfixOf`)
        -- five obligations, and the premises of the three whose premises no
        -- sample point met
        timesAsked dir "z3" `shouldReturn` 8

    -- The solver's point where the premises hold is replayed, as a
    -- counterexample is: a point the evaluator says they fail at is a defect.
    it "reports a point where the solver says the premises hold and the evaluator does not as an ENCODING DEFECT, exit 4" $
      withStubSolvers [("z3", ByPosition [("whether the premises", Says "sat\n((|l4_age| 20.0) (|l4.defined| true) (|l4.goal| true))" 0)] stubUnsat)] \_ env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", vacuousFixture]
        code `shouldBe` ExitFailure 4
        verdictOf 14 sout `shouldBe` "ENCODING"
        unwords (rowFor 14 sout) `shouldSatisfy` ("z3 says the premises hold at age = 20, but the evaluator says they are FALSE there" `isInfixOf`)

    -- premises-replay.l4 has its #ASSERTs on lines 9 and 13; the premises of
    -- each read `a` and not `b`.
    it "fills an input the premises do not read with its first sample value, and checks the claim there" $ withZ3 $ do
      Output _ sout _ <- runL4 bin ["prove", premisesReplayFixture, "--json"]
      let r = recordAt 9 (jsonRecords sout)
      jsonAt ["verdict"] r `shouldBe` Aeson.String "proved"
      jsonAt ["premises", "checked"] r `shouldBe` Aeson.Bool True
      case jsonAt ["premises", "witness"] r of
        Aeson.Array w ->
          [ (jsonAt ["name"] e, jsonAt ["value"] e) | e <- foldr (:) [] w ]
            `shouldBe` [(Aeson.String "a", fraction 1 15), (Aeson.String "b", fraction 0 1)]
        other -> expectationFailure ("premises.witness is not an array: " <> show other)

    -- A solver that says unsat to a FALSE assertion: the sample points all
    -- miss the premises, so only the replay of the solver's point where they
    -- hold can find it.
    it "reports a point where the premises hold and the evaluator finds the assertion FALSE as an ENCODING DEFECT, exit 4" $
      withStubSolvers [("z3", ByPosition [("whether the premises", Says "sat\n((|l4_a| (/ 1.0 15.0)) (|l4.defined| true) (|l4.goal| true))" 0)] stubUnsat)] \_ env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", premisesReplayFixture]
        code `shouldBe` ExitFailure 4
        verdictOf 9 sout `shouldBe` "proved"
        verdictOf 13 sout `shouldBe` "ENCODING"
        unwords (rowFor 13 sout) `shouldSatisfy`
          ("the solver proved it, but at a = 1 DIVIDED BY 15, b = 0, where the premises hold, the evaluator says it is FALSE" `isInfixOf`)

    it "leaves a proof standing, not checked at the solver's point, when that point cannot be given to the evaluator" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", premisesIrrationalFixture, "--json"]
      code `shouldBe` ExitSuccess
      let r = recordAt 7 (jsonRecords sout)
      jsonAt ["verdict"] r `shouldBe` Aeson.String "proved"
      jsonAt ["premises", "satisfiable"] r `shouldBe` Aeson.Bool True
      jsonAt ["premises", "checked"] r `shouldBe` Aeson.Bool False
      jsonAt ["premises", "reason"] r `shouldSatisfy` \case
        Aeson.String t -> "not a rational" `T.isInfixOf` t
        _ -> False
      Output _ human _ <- runL4 bin ["prove", premisesIrrationalFixture]
      unwords (rowFor 7 human) `shouldSatisfy` ("but the claim was not checked there" `isInfixOf`)

    it "writes the question about the premises beside the obligation's script with --emit-smt" $
      withSystemTempDirectory "l4-prove-premises-smt" \dir -> do
        Output code sout _ <- runL4 bin ["prove", vacuousFixture, "--emit-smt", dir]
        code `shouldBe` ExitSuccess
        sout `shouldSatisfy` ("5 obligation script(s) and 4 premises script(s) written; no solver was run" `isInfixOf`)
        script <- readFile (dir </> "vacuous-14-1-premises.smt2")
        script `shouldSatisfy` ("; l4 prove: whether the premises of the #ASSERT at vacuous.l4:14:" `isPrefixOf`)
        script `shouldSatisfy` ("(assert (and |l4.defined| |l4.goal|))" `isInfixOf`)
        doesFileExist (dir </> "vacuous-26-1-premises.smt2") `shouldReturn` False

  describe "--json" $ do
    it "gives each #ASSERT one record, with the vacuous verdict and the spot check's counts" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", vacuousFixture, "--json"]
      code `shouldBe` ExitSuccess
      let rs = jsonRecords sout
      length rs `shouldBe` 6
      length (outputLines sout) `shouldBe` 6
      let r14 = recordAt 14 rs
      jsonAt ["verdict"] r14 `shouldBe` Aeson.String "vacuous"
      jsonAt ["vacuous"] r14 `shouldBe` Aeson.Bool True
      jsonAt ["reason"] r14 `shouldBe` Aeson.String "no input satisfies the premises"
      jsonAt ["solver"] r14 `shouldBe` Aeson.String "z3"
      jsonAt ["no_answer"] r14 `shouldBe` Aeson.toJSON ([] :: [Aeson.Value])
      jsonAt ["spot_check", "guard_satisfied"] r14 `shouldBe` Aeson.Number 0
      jsonAt ["spot_check", "sampled"] r14 `shouldBe` jsonAt ["spot_check", "agreed"] r14
      jsonAt ["premises", "satisfiable"] r14 `shouldBe` Aeson.Bool False
      jsonAt ["premises", "smt_sha256"] r14 `shouldSatisfy` isSha256
      jsonAt ["smt_sha256"] r14 `shouldSatisfy` isSha256
      jsonAt ["column"] r14 `shouldBe` Aeson.Number 1
      jsonAt ["file"] r14 `shouldBe` Aeson.String (T.pack vacuousFixture)
      let r20 = recordAt 20 rs
      jsonAt ["verdict"] r20 `shouldBe` Aeson.String "proved"
      jsonAt ["vacuous"] r20 `shouldBe` Aeson.Bool False
      jsonAt ["spot_check", "guard_satisfied"] r20 `shouldSatisfy` (\v -> v /= Aeson.Null && v /= Aeson.Number 0)
      jsonAt ["premises", "satisfiable"] r20 `shouldBe` Aeson.Bool True
      let r23 = recordAt 23 rs
      jsonAt ["verdict"] r23 `shouldBe` Aeson.String "proved"
      jsonAt ["spot_check", "guard_satisfied"] r23 `shouldBe` Aeson.Number 0
      jsonAt ["premises", "satisfiable"] r23 `shouldBe` Aeson.Bool True
      jsonAt ["premises", "checked"] r23 `shouldBe` Aeson.Bool True
      case jsonAt ["premises", "witness"] r23 of
        Aeson.Array w -> map (jsonAt ["value"]) (toList' w) `shouldBe` [fraction 1 15]
        other -> expectationFailure ("premises.witness is not an array: " <> show other)
      let r26 = recordAt 26 rs
      jsonAt ["premises"] r26 `shouldBe` Aeson.Null
      jsonAt ["spot_check", "guard_satisfied"] r26 `shouldBe` Aeson.Null
      let r29 = recordAt 29 rs
      jsonAt ["verdict"] r29 `shouldBe` Aeson.String "decided"
      jsonAt ["vacuous"] r29 `shouldBe` Aeson.Bool True
      jsonAt ["fails"] r29 `shouldBe` Aeson.Bool False

    it "gives a counterexample's values typed, each number an exact fraction, and exits 2 as the report does" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", jsonFixture, "--json"]
      Output humanCode _ _ <- runL4 bin ["prove", jsonFixture]
      code `shouldBe` ExitFailure 2
      humanCode `shouldBe` code
      let rs = jsonRecords sout
          witness n = case jsonAt ["witness"] (recordAt n rs) of
            Aeson.Array w -> [ (jsonAt ["name"] e, jsonAt ["value"] e) | e <- toList' w ]
            _ -> []
      length rs `shouldBe` 7
      jsonAt ["verdict"] (recordAt 15 rs) `shouldBe` Aeson.String "refuted"
      witness 15 `shouldBe` [(Aeson.String "x", fraction 1 3)]
      case witness 18 of
        [(name, pair)] -> do
          name `shouldBe` Aeson.String "p"
          jsonAt ["constructor"] pair `shouldBe` Aeson.String "Pair"
          jsonAt ["fields", "share"] pair `shouldBe` fraction 2 7
          jsonAt ["fields", "paid"] pair `shouldBe` Aeson.Bool True
        other -> expectationFailure ("the witness of line 18 is not one input: " <> show other)
      jsonAt ["reason"] (recordAt 18 rs) `shouldSatisfy` \case
        Aeson.String t -> "the evaluator agrees" `T.isInfixOf` t
        _ -> False
      jsonAt ["verdict"] (recordAt 21 rs) `shouldBe` Aeson.String "proved"
      jsonAt ["witness"] (recordAt 21 rs) `shouldBe` Aeson.Null
      -- a negative fraction keeps its sign on the numerator
      witness 24 `shouldBe` [(Aeson.String "x", fraction (-1) 3)]
      -- an option with no fields has no "fields" key
      witness 27 `shouldBe` [(Aeson.String "c", Aeson.object [(Key.fromString "constructor", Aeson.String "Red")])]
      -- the evaluator's own answers, and whether each fails the file
      jsonAt ["verdict"] (recordAt 30 rs) `shouldBe` Aeson.String "decided"
      jsonAt ["fails"] (recordAt 30 rs) `shouldBe` Aeson.Bool True
      jsonAt ["solver"] (recordAt 30 rs) `shouldBe` Aeson.Null
      jsonAt ["smt_sha256"] (recordAt 30 rs) `shouldBe` Aeson.Null
      jsonAt ["verdict"] (recordAt 33 rs) `shouldBe` Aeson.String "decided"
      jsonAt ["fails"] (recordAt 33 rs) `shouldBe` Aeson.Bool False
      jsonAt ["fails"] (recordAt 15 rs) `shouldBe` Aeson.Null

    it "keeps both of two inputs of one name in a witness, in the report's order, told apart" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", jsonSameNameFixture, "--json"]
      Output _ human _ <- runL4 bin ["prove", jsonSameNameFixture]
      code `shouldBe` ExitFailure 2
      unwords (rowFor 14 human) `shouldSatisfy` ("counterexample: age = " `isInfixOf`)
      case jsonAt ["witness"] (recordAt 14 (jsonRecords sout)) of
        Aeson.Array w -> do
          let es = toList' w
          map (jsonAt ["name"]) es `shouldBe` [Aeson.String "age", Aeson.String "age"]
          -- declared on lines 5 and 11, so the first is the first section's
          map (jsonAt ["line"]) es `shouldBe` [Aeson.Number 5, Aeson.Number 11]
          length (nubJson (map (jsonAt ["symbol"]) es)) `shouldBe` 2
          -- the first age is over 5, the second under -2, as the report prints them
          let num e = case jsonAt ["value", "num"] e of Aeson.Number n -> n; _ -> 0
              den e = case jsonAt ["value", "den"] e of Aeson.Number n -> n; _ -> 0
          case es of
            [first, second] -> do
              num first `shouldSatisfy` (> 5 * den first)
              num second `shouldSatisfy` (< (-2) * den second)
            _ -> expectationFailure "not two entries"
        other -> expectationFailure ("witness is not an array: " <> show other)

    it "lists the solvers that gave no answer, in order" $
      withStubSolvers [("z3", Says "unknown" 0), ("cvc5", stubUnsat)] \_ env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", secondHoldsFixture, "--json"]
        code `shouldBe` ExitSuccess
        let r = recordAt 6 (jsonRecords sout)
        jsonAt ["solver"] r `shouldBe` Aeson.String "cvc5"
        case jsonAt ["no_answer"] r of
          Aeson.Array a -> map (jsonAt ["solver"]) (toList' a) `shouldBe` [Aeson.String "z3"]
          other -> expectationFailure ("no_answer is not an array: " <> show other)
        jsonAt ["no_answer"] r `shouldSatisfy` \v -> case v of
          Aeson.Array a -> all (\e -> case jsonAt ["reason"] e of Aeson.String t -> "unknown" `T.isInfixOf` t; _ -> False) (toList' a)
          _ -> False

    it "keeps the report's exit statuses for unknown (3) and an encoding defect (4)" $ withZ3 $ do
      Output unknownCode unknownOut _ <- runL4 bin ["prove", outOfFragmentFixture, "--json"]
      unknownCode `shouldBe` ExitFailure 3
      jsonAt ["verdict"] (recordAt 6 (jsonRecords unknownOut)) `shouldBe` Aeson.String "unknown"
      jsonAt ["smt_sha256"] (recordAt 6 (jsonRecords unknownOut)) `shouldBe` Aeson.Null
      Output defectCode defectOut _ <- runL4 bin ["prove", defectFixture, "--json"]
      defectCode `shouldBe` ExitFailure 4
      jsonAt ["verdict"] (recordAt 17 (jsonRecords defectOut)) `shouldBe` Aeson.String "encoding defect"

    -- Each hash against its own file, so that a test fails if the two were
    -- swapped.
    it "gives the SHA-256 of exactly the scripts --emit-smt writes, the obligation's and the premises'" $ withZ3 $
      withSystemTempDirectory "l4-prove-json-smt" \dir -> do
        Output emitCode _ _ <- runL4 bin ["prove", vacuousFixture, "--emit-smt", dir]
        emitCode `shouldBe` ExitSuccess
        Output _ sout _ <- runL4 bin ["prove", vacuousFixture, "--json"]
        let rs = jsonRecords sout
            sha file = do
              bytes <- BS.readFile (dir </> file)
              pure (Aeson.String (T.pack (show (hash bytes :: Digest SHA256))))
        forM_ [14, 17, 20, 23, 26 :: Int] \n -> do
          expected <- sha ("vacuous-" <> show n <> "-1.smt2")
          jsonAt ["smt_sha256"] (recordAt n rs) `shouldBe` expected
        -- the premises question is asked where no sample point met them
        forM_ [14, 17, 23 :: Int] \n -> do
          expected <- sha ("vacuous-" <> show n <> "-1-premises.smt2")
          jsonAt ["premises", "smt_sha256"] (recordAt n rs) `shouldBe` expected
 where
  toList' = foldr (:) []
  nubJson = foldr (\x acc -> if x `elem` acc then acc else x : acc) []

-- | DATE (specs/proposals/VERIFICATION-BACKEND-LOWERING-SPEC.md, R-V7 as
-- amended): a date is a day, a month and a year, every date the solver
-- chooses is a real one in ANY year, and what the lowering cannot say of a
-- date it refuses by name.
datesSpec :: FilePath -> Spec
datesSpec bin = describe "dates" $ do
  it "proves and refutes over a DATE with no bound on the year, and the evaluator agrees at each counterexample" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", datesCalendarFixture]
    code `shouldBe` ExitFailure 2
    forM_ [16, 19, 22, 28, 31, 42, 55] \n -> verdictOf n sout `shouldBe` "proved"
    forM_ [13, 25, 35, 39, 45, 58] \n -> do
      verdictOf n sout `shouldBe` "refuted"
      unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)
    sout `shouldSatisfy` ("coverage: 13 #ASSERT: 0 decided by evaluation, not re-proved; 13 obligations: 7 proved, 6 refuted, 0 unknown" `isInfixOf`)
    -- a rule of the file that builds a date from a number is not refused by the safety check
    unwords (rowFor 58 sout) `shouldSatisfy` ("the assertion raises there: DATE_FROM_DMY expects integer year" `isInfixOf`)
    -- "every date's year is at least 1" is false only at a year before 1
    unwords (rowFor 13 sout) `shouldSatisfy` ("counterexample: d = DATE_FROM_DMY OF" `isInfixOf`)
    Output _ jout _ <- runL4 bin ["prove", "--solver", "z3", datesCalendarFixture, "--json"]
    let year = case jsonAt ["witness"] (recordAt 13 (jsonRecords jout)) of
          Aeson.Array ws | [w] <- toList ws -> jsonAt ["value", "date", "year"] w
          _ -> Aeson.Null
    year `shouldSatisfy` \case Aeson.Number n -> n <= 0; _ -> False
    jsonAt ["value", "date", "month"] (case jsonAt ["witness"] (recordAt 13 (jsonRecords jout)) of
      Aeson.Array ws | [w] <- toList ws -> w
      _ -> Aeson.Null) `shouldSatisfy` \case Aeson.Number n -> n >= 1 && n <= 12; _ -> False

  it "counts as raising the points at which DATE_FROM_DMY has no date to give, a fraction among them, and the evaluator raises there" $ withZ3 $ do
    Output _ sout _ <- runL4 bin ["prove", "--solver", "z3", datesCalendarFixture]
    -- 30 February in any year
    unwords (rowFor 35 sout) `shouldSatisfy` ("the assertion raises there: DATE_FROM_DMY produced an invalid date from day=30, month=2" `isInfixOf`)
    -- a year that is not a whole number: the only way this one fails
    unwords (rowFor 39 sout) `shouldSatisfy` ("the assertion raises there: DATE_FROM_DMY expects integer year" `isInfixOf`)
    unwords (rowFor 39 sout) `shouldNotSatisfy` ("report this as a bug" `isInfixOf`)
    -- a century year that 400 does not divide is not a leap year
    unwords (rowFor 45 sout) `shouldSatisfy` ("the assertion raises there: DATE_FROM_DMY produced an invalid date from day=29, month=2" `isInfixOf`)

  it "holds the dates of a record two deep, and of either option of a choice, to be dates" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", datesRecordsFixture]
    code `shouldBe` ExitFailure 2
    forM_ [39, 45, 51] \n -> verdictOf n sout `shouldBe` "proved"
    forM_ [42, 48] \n -> do
      verdictOf n sout `shouldBe` "refuted"
      unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

  it "refuses by name what it cannot say of a date, each as unknown, and exits 3" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", datesRefusedFixture]
    code `shouldBe` ExitFailure 3
    let expected =
          [ (36, "out of fragment: TODAY")
          , (39, "out of fragment: RULES EFFECTIVE DATE")
          , (42, "out of fragment: DATEVALUE")
          , (45, "out of fragment: EVER BETWEEN")
          , (48, "out of fragment: a DATE inside a type that contains itself")
          , (51, "out of fragment: the type `TIME`")
          -- the rule `Date` counts the days before a month with, called on its own
          , (55, "out of fragment: recursion in `Months since year start to days`")
          ]
    forM_ expected \(n, why) -> do
      verdictOf n sout `shouldBe` "unknown"
      unwords (rowFor n sout) `shouldSatisfy` (why `isInfixOf`)
    sout `shouldSatisfy` ("coverage: 7 #ASSERT: 0 decided by evaluation, not re-proved; 7 obligations: 0 proved, 0 refuted, 7 unknown" `isInfixOf`)

  -- `add months` of a number of months that is an input. z3 4.8.12, 4.13.0 and
  -- 4.16.0 each settle it in under a second (measured 2026-12-18), so the real
  -- z3 is held to proved. What a solver that gives no answer in time leaves it is
  -- pinned with one that hangs.
  it "reports `add months` of an input number of months as unknown with a timeout, and never as proved, when the solver gives no answer" $
    withStubSolvers [("z3", Hangs)] \_ env -> do
      Output code sout _ <- runL4WithEnv (Just env) bin ["prove", "--solver", "z3", "--timeout", "1", datesAddMonthsInputFixture]
      code `shouldBe` ExitFailure 3
      verdictOf 13 sout `shouldBe` "unknown"
      unwords (rowFor 13 sout) `shouldSatisfy` ("timeout after 1s" `isInfixOf`)

  it "proves `add months` of an input number of months with z3" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", datesAddMonthsInputFixture]
    code `shouldBe` ExitSuccess
    verdictOf 13 sout `shouldBe` "proved"

  -- Day numbers. DATE_SERIAL is the number of days since 1 January of the year 0, less one,
  -- and DATE_FROM_SERIAL floors its number (`Instant.hs`, `dayNumberFromDay` and
  -- `serialToUTCTime`). Each case of dates-day-numbers.l4 pins the inputs to one point: the
  -- value `l4 run` gives there is PROVED and that value plus one REFUTED, with the evaluator
  -- agreeing at the counterexample (which is the solver's own date, replayed). The same cases
  -- on literal inputs are in dates-day-numbers-evaluated.l4, which the evaluator decides
  -- itself, so the values are the evaluator's and not the solver's.
  it "reads a day number as the evaluator does: the value it gives is proved and that value plus one refuted, at the dates that matter" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", datesDayNumbersFixture]
    code `shouldBe` ExitFailure 2
    forM_ [26, 30, 34, 38, 42, 46, 50, 54, 58, 62, 66, 70, 74, 78, 82, 86, 90, 94, 98, 102, 106, 110, 114, 118, 122, 126, 130, 134, 138, 142, 146, 150, 154, 158, 162, 193, 197, 201, 205, 209] \n -> verdictOf n sout `shouldBe` "proved"
    forM_ [27, 31, 35, 39, 43, 47, 51, 55, 59, 63, 67, 71, 75, 79, 83, 87, 91, 95, 99, 103, 107, 111, 115, 119, 123, 127, 131, 135, 139, 143, 147, 151, 155, 159, 163, 194, 198, 202, 206, 210] \n -> do
      verdictOf n sout `shouldBe` "refuted"
      unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agrees: the assertion is FALSE there" `isInfixOf`)
    -- a call that raises: the evaluator agrees that it raises
    forM_ [166, 169, 172, 175] \n -> do
      verdictOf n sout `shouldBe` "refuted"
      unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agrees: the assertion raises there" `isInfixOf`)
    sout `shouldSatisfy` ("coverage: 86 #ASSERT: 0 decided by evaluation, not re-proved; 86 obligations: 40 proved, 44 refuted, 2 unknown" `isInfixOf`)

  -- a REFUSE (the library's YMD, of a day that month has not) is the rule's own answer: neither
  -- TRUE nor FALSE, so not a counterexample (R-V4), and not a proof either
  it "reports a point at which `YMD` refuses as unknown, saying where, and never as refuted or proved" $ withZ3 $ do
    Output _ sout _ <- runL4 bin ["prove", "--solver", "z3", datesDayNumbersFixture]
    forM_ [ (178, "YMD: that month has no such day in that year")
          , (181, "YMD: the month is not a whole number from 1 to 12")
          ] \(n, reason) -> do
      verdictOf n sout `shouldBe` "unknown"
      unwords (rowFor n sout) `shouldSatisfy` ("is refused, not decided, at" `isInfixOf`)
      unwords (rowFor n sout) `shouldSatisfy` (reason `isInfixOf`)
    Output code2 sout2 _ <- runL4 bin ["prove", "--solver", "z3", datesDayArithmeticFixture]
    code2 `shouldBe` ExitFailure 2
    verdictOf 119 sout2 `shouldBe` "unknown"
    unwords (rowFor 119 sout2) `shouldSatisfy` ("is refused, not decided, at" `isInfixOf`)
    -- the same claim, where the day, month and year make a date, is proved
    verdictOf 114 sout2 `shouldBe` "proved"

  it "decides the cases of that fixture by itself, with the values the solver was held to" $ do
    Output code sout _ <- runL4 bin ["prove", datesDayNumbersEvaluatedFixture]
    code `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("coverage: 40 #ASSERT: 40 decided by evaluation, not re-proved; 0 obligations: 0 proved, 0 refuted, 0 unknown" `isInfixOf`)

  -- A rule of one's own around DATE_FROM_SERIAL is called twice, at different arguments, in one
  -- assertion. One fresh constant for the date, written once in the rule's body, would be one
  -- date for both calls, the two calls' facts would contradict each other, and every claim
  -- about the pair would be "proved". Here a function symbol takes one date for each day
  -- number: the false claim is REFUTED and the true counterpart PROVED, and so with the
  -- library's `Date` (the first of January of year y and of year y + 1).
  -- The lines: 48/51 are the pair through a rule of one's own, 54/56 through a local of the rule,
  -- 59/61 through `Date`; 128 to 149 are the claims that were refused by name before day numbers
  -- were read, each with its own verdict.
  it "refutes a false claim that calls a rule around DATE_FROM_SERIAL, or `Date`, at two different arguments, and proves the true one" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", datesDayArithmeticFixture]
    code `shouldBe` ExitFailure 2
    forM_ [51, 56, 61, 64, 69, 74, 79, 84, 89, 94, 96, 101, 109, 114, 128, 137, 140, 143, 149] \n -> verdictOf n sout `shouldBe` "proved"
    forM_ [48, 54, 59, 66, 71, 76, 81, 86, 91, 98, 103, 106, 111, 116, 131, 134, 146] \n -> do
      verdictOf n sout `shouldBe` "refuted"
      unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agrees: the assertion is FALSE there" `isInfixOf`)
    sout `shouldSatisfy` ("coverage: 38 #ASSERT: 0 decided by evaluation, not re-proved; 38 obligations: 20 proved (1 vacuous), 17 refuted, 1 unknown" `isInfixOf`)

  -- The question whether the premises of an implication can hold is asked when no sample point
  -- meets them. Premises that no input meets, which only what is true of day numbers shows
  -- (719527 is in 1970), make a proof vacuous only if that question states the same facts the
  -- proof does: the script it runs is the one emitted, and it states them.
  it "states the facts about day numbers in the script that asks whether the premises can hold, as in the one that asks the question" $ withZ3 $ do
    Output _ sout _ <- runL4 bin ["prove", "--solver", "z3", datesDayArithmeticFixture]
    verdictOf 125 sout `shouldBe` "proved"
    unwords (rowFor 125 sout) `shouldSatisfy` ("vacuous: no input satisfies the premises" `isInfixOf`)
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      Output code _ _ <- runL4 bin ["prove", datesDayArithmeticFixture, "--emit-smt", dir]
      code `shouldBe` ExitSuccess
      obligation <- readFile (dir </> "dates-day-arithmetic-125-1.smt2")
      premises <- readFile (dir </> "dates-day-arithmetic-125-1-premises.smt2")
      forM_ [obligation, premises] \script -> do
        script `shouldSatisfy` ("(declare-fun |l4.civil| (Int) |l4.Date|)" `isInfixOf`)
        script `shouldSatisfy` ("(assert (|l4.cdef| (to_int |l4_s|)))" `isInfixOf`)
      -- and the question about the premises is the premises, not the negated assertion
      premises `shouldSatisfy` ("(assert (and |l4.defined| |l4.goal|))" `isInfixOf`)
      obligation `shouldSatisfy` ("(assert (not (and |l4.defined| |l4.goal|)))" `isInfixOf`)

  it "states the facts of a rule that reads a day number once for each call of it, in the companion of its body" $
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      Output code _ _ <- runL4 bin ["prove", datesDayArithmeticFixture, "--emit-smt", dir]
      code `shouldBe` ExitSuccess
      script <- readFile (dir </> "dates-day-arithmetic-51-1.smt2")
      -- the rule's own facts, over the rule's parameter, written once ...
      script `shouldSatisfy` ("(define-fun |l4fact_the date numbered| ((|l4p_k| Real)) Bool (|l4.cdef| (to_int |l4p_k|)))" `isInfixOf`)
      -- ... and stated at each of its two calls, at its own argument
      script `shouldSatisfy` ("(|l4fact_the date numbered| (+ |l4_n| 1.0))" `isInfixOf`)
      script `shouldSatisfy` ("(|l4fact_the date numbered| |l4_n|)" `isInfixOf`)

  -- `l4 prove` and `l4 coverage` read a DATE and a day number (the reports of what `l4 coverage` reads are in
  -- CliTest.CoverageDates and CliTest.CoverageDayNumbers), and the Catala witness gate reads neither. A decision of a day number that
  -- `l4 coverage` is asked about is covered at leaf level, with the day number of a date and of a date made from a number; before
  -- 2026-12-20 each was refused at the day number, by name (`is a late day`, which asks for the library's YMD, was refused at its
  -- DATE_FROM_SERIAL, and is refused now at the REFUSE that YMD has, as a REFUSE in a condition is). The output is read with the
  -- carriage returns taken out (as CliTest.Catala reads its), so that a literal "\n" in an assertion holds where the output has "\r\n".
  it "reads a day number in `l4 coverage`, where a DATE is read too, and still refuses the library's YMD at its REFUSE" $ withZ3 $ do
    Output code soutRaw _ <- runL4 bin ["coverage", datesDayNumbersCoverageFixture, "--all"]
    let sout = filter (/= '\r') soutRaw
    code `shouldBe` ExitFailure 3
    -- a DATE input, and a day number compared with a number
    sout `shouldSatisfy` ("Decision `is late`  (dates-day-numbers-coverage.l4:5:1-7:48)\n  Inputs: d\n  Cover points (1):\n    c0  (DATE_SERIAL OF d) AT LEAST 740000" `isInfixOf`)
    -- a number made a date, and its day number compared with a number
    sout `shouldSatisfy` ("Decision `is a late number`  (dates-day-numbers-coverage.l4:9:1-11:76)\n  Inputs: n\n  Cover points (1):\n    c0  (DATE_SERIAL OF (DATE_FROM_SERIAL OF n)) AT LEAST 740000" `isInfixOf`)
    forM_ ["is late", "is a late number"] \name ->
      sout `shouldSatisfy` (("Decision `" <> name <> "`") `isInfixOf`)
    sout `shouldSatisfy` ("Buckets (2 combinations: 2 witnessed, 0 proved impossible, none undecided)" `isInfixOf`)
    -- the library's YMD has a REFUSE, which `l4 coverage` refuses by name as it did
    sout `shouldSatisfy` ("Decision `is a late day`  (dates-day-numbers-coverage.l4:13:1-15:47)\n  NOT COVERED: out of fragment: this kind of expression." `isInfixOf`)
    sout `shouldSatisfy` ("Coverage: 2 decisions covered (2 cover points, 4 buckets);" `isInfixOf`)
    sout `shouldSatisfy` ("nothing undecided; every decision at leaf level; NOT COVERED: `is a late day`;" `isInfixOf`)

  -- What `l4 prove` compares is, first, the printed text of each definition: a name is one thing (its
  -- brackets and its spaces are its own), and only a plain natural-language annotation in square
  -- brackets (no `[`, backtick, quote or backslash in it), and the white space between words, are left
  -- out. (Second, what each name is bound to: the two tests after the next one.)
  it "does not take a `[` in one name and a `]` in another for an annotation's brackets, and so hides nothing that lies between them" $ withZ3 $ do
    -- `Date` of that copy is 1 January 1999 on the 17th of any month under `l4 run` (the first
    -- version read it as the library's and proved that it never is)
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", datesOwnBracketsFixture]
    code `shouldBe` ExitFailure 3
    verdictOf 8 sout `shouldBe` "unknown"
    unwords (rowFor 8 sout) `shouldSatisfy` ("out of fragment: recursion in `Months since year start to days`" `isInfixOf`)

  -- The printer writes the `]` in an annotation as `\\]` and not its `[`, so an annotation can hold a `]`
  -- and then a `[`. Only a plain annotation (no `[`, backtick, quote or backslash) is left out of the
  -- text that is compared; this one is kept, and is not the library's. (A check that left out up to the
  -- first `]` took the copy for the library's, and could leave text of the annotation where code is.)
  it "does not read a copy whose annotation holds a `]` and then a `[` as the library's" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", datesOwnAnnoBracketFixture]
    code `shouldBe` ExitFailure 3
    verdictOf 7 sout `shouldBe` "unknown"
    unwords (rowFor 7 sout) `shouldSatisfy` ("out of fragment: recursion in `Months since year start to days`" `isInfixOf`)

  -- A name is the library's only if it is written as the library's is, and what it is bound to is the
  -- library's too. The printer writes a name as it is written, so `y _` is printed `y _` and is not the
  -- library's `y` (the second test below). What a printed text cannot say is what a name is bound to, since
  -- a section GIVEN is in none: under a section whose GIVEN `Months in a year` is 13, the nearer name, a
  -- reading written `Months in a year` is that GIVEN and not the library's definition (12). So the copy of
  -- owncapturemonths.l4 is the library's word for word and its `Days in month` divides by 13 (under
  -- `l4 run`, `Date 1 39 2021` is 3 March 2024 and not 1 March 2024, so the claim is false at month 39 of
  -- 2021). It is refused as recursion, by name. Its twin, which puts the section after the five
  -- definitions so that nothing reads it, is read as the library's and proved, and so is the twin of the
  -- copy below, which writes y as the library does beside a section GIVEN y: the local hides it.
  it "does not read a copy as the library's when a reading of a name in it is a section GIVEN, though its text is the library's" $ withZ3 $ do
    forM_ [(datesCaptureMonthsFixture, 11)] \(fixture, line) -> do
      Output code sout _ <- runL4 bin ["prove", "--solver", "z3", fixture]
      code `shouldBe` ExitFailure 3
      verdictOf line sout `shouldBe` "unknown"
      unwords (rowFor line sout) `shouldSatisfy` ("out of fragment: recursion in `Months since year start to days`" `isInfixOf`)
    forM_ [(datesCaptureFaithfulFixture, 9), (datesCaptureMonthsFaithfulFixture, 10)] \(fixture, line) -> do
      Output code sout _ <- runL4 bin ["prove", "--solver", "z3", fixture]
      code `shouldBe` ExitSuccess
      verdictOf line sout `shouldBe` "proved"

  -- `y _` and `y` are two names. A copy whose local is written `y _`, and one of whose readings is the
  -- section GIVEN y, is not the library's: its text says `y _` where the library's says `y`. (Before the
  -- printer wrote `y _` as it is written it wrote `y`, and a check of the text alone read this copy as
  -- the library's; under `l4 run` `Date 1 3 100` is 2 March 100 in it, and the claim is false at year 100.)
  it "does not read a copy whose local is written `y _` as the library's, since a name is read as it is written" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", datesCaptureFixture]
    code `shouldBe` ExitFailure 3
    verdictOf 10 sout `shouldBe` "unknown"
    unwords (rowFor 10 sout) `shouldSatisfy` ("out of fragment: recursion in `Months since year start to days`" `isInfixOf`)

  -- The same edit made in daydate.l4 itself, which a JL4_LIBRARY_PATH can put in place of the library
  -- compiled in. The test copies this checkout's libraries to a directory of its own, edits the copy of
  -- daydate.l4 by a text replacement (and fails if the text it edits has changed), and runs the same
  -- file three times: with an unedited copy, with the edited one, and with the library compiled in.
  it "does not read the library's Date from a JL4_LIBRARY_PATH whose daydate.l4 has a reading bound to a section GIVEN" $ withZ3 $ do
    withSystemTempDirectory "l4-prove-libpath" \tmp -> do
      libraries <- makeAbsolute (".." </> "jl4-core" </> "libraries")
      names <- filter (".l4" `isSuffixOf`) <$> listDirectory libraries
      forM_ names \n -> copyFile (libraries </> n) (tmp </> n)
      -- (a checkout can carry carriage returns; the text below is matched without them)
      original <- T.replace "\r\n" "\n" . TE.decodeUtf8 <$> BS.readFile (tmp </> "daydate.l4")
      let leapOld = T.unlines
            [ "GIVEN year  IS A NUMBER"
            , "GIVETH A BOOLEAN"
            , "@nlg %year% is a leap year"
            , "`is leap year` MEANS"
            , "            y MODULO 4   EQUALS 0"
            , "    AND NOT y MODULO 100 EQUALS 0"
            , "    OR      y MODULO 400 EQUALS 0"
            , "    WHERE"
            , "      y MEANS FLOOR year"
            ]
          leapNew = T.unlines
            [ "§§ `Leap years`"
            , "    GIVEN y IS A NUMBER"
            , ""
            , "GIVEN year  IS A NUMBER"
            , "GIVETH A BOOLEAN"
            , "@nlg %year% is a leap year"
            , "`is leap year` MEANS"
            , "            `y _` MODULO 4   EQUALS 0"
            , "    AND NOT y MODULO 100 EQUALS 0"
            , "    OR      `y _` MODULO 400 EQUALS 0"
            , "    WHERE"
            , "      `y _` MEANS FLOOR year"
            ]
      unless (leapOld `T.isInfixOf` original) $
        expectationFailure "the `is leap year` of daydate.l4 is not the text this test edits: update the test"
      parent <- getEnvironment
      let withLibrary dir = Just (("JL4_LIBRARY_PATH", dir) : filter ((/= "JL4_LIBRARY_PATH") . fst) parent)
      -- an unedited copy of the libraries first: the claim is proved there, so the copy is not what refuses it
      Output codeCopy soutCopy _ <- runL4WithEnv (withLibrary tmp) bin ["prove", "--solver", "z3", datesLibPathFixture]
      codeCopy `shouldBe` ExitSuccess
      verdictOf 10 soutCopy `shouldBe` "proved"
      BS.writeFile (tmp </> "daydate.l4") (TE.encodeUtf8 (T.replace leapOld leapNew original))
      Output code sout _ <- runL4WithEnv (withLibrary tmp) bin ["prove", "--solver", "z3", datesLibPathFixture]
      code `shouldBe` ExitFailure 3
      verdictOf 10 sout `shouldBe` "unknown"
      unwords (rowFor 10 sout) `shouldSatisfy` ("out of fragment: recursion in `Months since year start to days`" `isInfixOf`)
    Output codeEmbedded soutEmbedded _ <- runL4EmbeddedOnly bin ["prove", "--solver", "z3", datesLibPathFixture]
    codeEmbedded `shouldBe` ExitSuccess
    verdictOf 10 soutEmbedded `shouldBe` "proved"

  it "still reads a copy whose annotations are other words as the library's" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", datesOwnWordedFixture]
    code `shouldBe` ExitFailure 2
    verdictOf 7 sout `shouldBe` "proved"
    verdictOf 9 sout `shouldBe` "refuted"

  -- A `Date` that is not the library's is read as it is written. Where it still reaches the rule
  -- that calls itself (`Months since year start to days`) that is a refusal as recursion, as the
  -- fixtures above show; where it does not, there is nothing to refuse, and it is proved and
  -- refuted as the evaluator would say, as any other rule is.
  it "reads a `Date` that does not reach the recursive rule as it is written, whether it is in a copy of the library or one's own" $ withZ3 $ do
    forM_ [(datesOwnDmyFixture, 10, 13, 16), (datesOwnThreeFixture, 14, 17, 20)] \(fixture, kept, false, raises) -> do
      Output code sout _ <- runL4 bin ["prove", "--solver", "z3", fixture]
      code `shouldBe` ExitFailure 2
      verdictOf kept sout `shouldBe` "proved"
      verdictOf false sout `shouldBe` "refuted"
      unwords (rowFor false sout) `shouldSatisfy` ("the evaluator agrees: the assertion is FALSE there" `isInfixOf`)
      -- the library's `Date` rolls 31 April into May; this one has no such date, and says so
      verdictOf raises sout `shouldBe` "refuted"
      unwords (rowFor raises sout) `shouldSatisfy` ("the evaluator agrees: the assertion raises there: DATE_FROM_DMY produced an invalid date from day=31, month=4" `isInfixOf`)

  it "refuses a copy in which a name differs from the library's by a space" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", datesOwnSpacedFixture]
    code `shouldBe` ExitFailure 3
    verdictOf 7 sout `shouldBe` "unknown"
    unwords (rowFor 7 sout) `shouldSatisfy` ("out of fragment: recursion in `Months since year start to days`" `isInfixOf`)

  -- The evaluator reads the library's `Date` by a rule that calls itself once for each month, and stops
  -- at a recursion depth of about a million (`Date 1 1000000 2020`); `l4 prove` reads `Date` for every
  -- month. That stop is the evaluator's limit, not a counterexample and not a defect of the encoding.
  it "does not count the evaluator's recursion limit, at a month of a million, against a claim about `Date`" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", datesBigMonthFixture]
    code `shouldBe` ExitFailure 3
    -- true at every month, those the evaluator cannot count to among them
    verdictOf 12 sout `shouldBe` "proved"
    -- false only at a month of a million or more: the evaluator cannot say, so it is unknown (once
    -- it was an ENCODING DEFECT, as a raise at a point the solver said was FALSE)
    verdictOf 14 sout `shouldBe` "unknown"
    unwords (rowFor 14 sout) `shouldSatisfy` ("the evaluator stopped at a limit there before it could say: Stack overflow" `isInfixOf`)
    sout `shouldNotSatisfy` ("ENCODING DEFECT" `isInfixOf`)

  -- The library's `Date` rolls a month below 1 back into the year before (month 0 is December of the year
  -- before, legalese/l4-ide#1625), and `l4 prove` reads `Date` in closed form, which must say the same: a
  -- closed form that kept a month below 2 in January would disagree with the evaluator, whose replay of
  -- a counterexample and whose samples of a proof would then show as an ENCODING DEFECT.
  it "reads a month below 1 in `Date` as the evaluator does, back into the year before" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", datesMonthBelowOneFixture]
    code `shouldBe` ExitFailure 2
    -- month 0 of 2026, and three months before February: written out, so decided by evaluation
    verdictOf 14 sout `shouldBe` "decided"
    verdictOf 17 sout `shouldBe` "decided"
    -- a variable month, a fraction from 0 to 1, the 12 months from -11 to 0, any month below 1: proved,
    -- and each of them tried at sample points by the evaluator
    verdictOf 20 sout `shouldBe` "proved"
    verdictOf 23 sout `shouldBe` "proved"
    verdictOf 29 sout `shouldBe` "proved"
    unwords (rowFor 23 sout) `shouldSatisfy` ("the evaluator agreed at" `isInfixOf`)
    -- the 24 months from -23 to 0 reach back two years: refuted, and the evaluator's replay agrees
    verdictOf 26 sout `shouldBe` "refuted"
    unwords (rowFor 26 sout) `shouldSatisfy` ("counterexample: m = -" `isInfixOf`)
    unwords (rowFor 26 sout) `shouldSatisfy` ("the evaluator agrees: the assertion is FALSE there" `isInfixOf`)
    sout `shouldNotSatisfy` ("ENCODING DEFECT" `isInfixOf`)

  -- A REFUSE of a DATE is not only the library's `YMD`: a rule of one's own in an imported file has one
  -- too, and takes the same path (in the file being proved it is unknown, out of fragment, as before).
  it "reports a point at which a rule of one's own, in an imported file, refuses a date as unknown, naming the refusal" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", refuseImportedFixture]
    code `shouldBe` ExitFailure 3
    verdictOf 10 sout `shouldBe` "unknown"
    unwords (rowFor 10 sout) `shouldSatisfy` ("is refused, not decided, at" `isInfixOf`)
    unwords (rowFor 10 sout) `shouldSatisfy` ("The model refuses to answer: no such date" `isInfixOf`)
    verdictOf 12 sout `shouldBe` "proved"

  -- The five shapes of a rule that refuses in the file being proved (before a REFUSE was lowered, each was
  -- unknown, out of fragment): a claim that reaches the refusal is unknown, saying where and what the rule said,
  -- and one whose premises keep it from the refusal, or that has the refusal in a local nothing uses, is proved.
  it "reads each of five shapes of a rule that refuses in the file being proved: unknown where the refusal is reached, proved where it is not" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", refuseInFileFixture]
    code `shouldBe` ExitFailure 3
    forM_ [(31, "no such date"), (33, "no such date for this n"), (37, "no number")] \(n, sentence) -> do
      verdictOf n sout `shouldBe` "unknown"
      unwords (rowFor n sout) `shouldSatisfy` ("is refused, not decided, at" `isInfixOf`)
      unwords (rowFor n sout) `shouldSatisfy` ((": The model refuses to answer: " <> sentence) `isInfixOf`)
    forM_ [35, 39] \n -> verdictOf n sout `shouldBe` "proved"
    sout `shouldNotSatisfy` ("out of fragment" `isInfixOf`)

  -- A REFUSE the proof reaches is a point at which the claim is not decided (the semantics RATCHET asks for, which the
  -- library's `YMD` already has): in a rule that takes an input, in each position and over each sort tried here, a claim
  -- with no premise that keeps it from the REFUSE is unknown, naming the point and the rule's own sentence, and is not
  -- refuted at it; one whose premises do is proved; and one that is false at a point that reaches no REFUSE is refuted,
  -- the evaluator agreeing.
  describe "a REFUSE the proof reaches" $ do
    let sentenceOf n sout sentence = do
          verdictOf n sout `shouldBe` "unknown"
          unwords (rowFor n sout) `shouldSatisfy` ("is refused, not decided, at" `isInfixOf`)
          unwords (rowFor n sout) `shouldSatisfy` ((": The model refuses to answer: " <> sentence) `isInfixOf`)
          unwords (rowFor n sout) `shouldNotSatisfy` ("counterexample:" `isInfixOf`)
        refutedAt n sout = do
          verdictOf n sout `shouldBe` "refuted"
          unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agrees: the assertion is FALSE there" `isInfixOf`)
          unwords (rowFor n sout) `shouldNotSatisfy` ("is refused" `isInfixOf`)

    it "is unknown, proved or refuted as the claim's premises say, in each position of a rule with an input, over a NUMBER" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver", "z3", refusePositionsFixture]
      code `shouldBe` ExitFailure 2
      forM_ [ (89, "negative in an if"), (93, "negative in a branch"), (97, "negative in a consider")
            , (101, "negative in a where"), (105, "negative in a let"), (109, "negative in an operand")
            , (113, "negative in an argument"), (117, "never answers") ] \(n, sentence) ->
        sentenceOf n sout sentence
      forM_ [90, 94, 98, 102, 106, 110, 114] \n -> do
        verdictOf n sout `shouldBe` "proved"
        unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agreed at " `isInfixOf`)
      forM_ [91, 95, 99, 103, 107, 111, 115] \n -> refutedAt n sout
      -- premises that no input meets: vacuous, as for any claim
      unwords (rowFor 118 sout) `shouldSatisfy` ("vacuous: no input satisfies the premises" `isInfixOf`)

    it "does not count a REFUSE the evaluator does not reach: a branch not taken, the second operand of AND, OR and IMPLIES that is not evaluated, a local nothing uses" $ withZ3 $ do
      Output _ sout _ <- runL4 bin ["prove", "--solver", "z3", refusePositionsFixture]
      forM_ [120, 121, 122, 123, 124] \n -> do
        verdictOf n sout `shouldBe` "proved"
        unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agreed at " `isInfixOf`)

    it "reads a REFUSE of a BOOLEAN, a DATE, an enumeration, a record that holds a date and a choice that holds itself" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver", "z3", refuseSortsFixture]
      code `shouldBe` ExitFailure 2
      forM_ [ (47, "no boolean below 0"), (52, "no date below 0"), (56, "no colour below 0")
            , (60, "no item below 0"), (66, "no tree below 0") ] \(n, sentence) -> sentenceOf n sout sentence
      forM_ [48, 49, 53, 57, 61, 62, 64, 67] \n -> verdictOf n sout `shouldBe` "proved"
      forM_ [50, 54, 58, 63, 68] \n -> refutedAt n sout
      sout `shouldNotSatisfy` ("ENCODING DEFECT" `isInfixOf`)

    it "reads a REFUSE in a rule that calls a rule that refuses, two levels down, and in a rule of an imported file" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver", "z3", refuseNumbersFixture]
      code `shouldBe` ExitFailure 2
      forM_ [ (21, "level one has no answer below 0"), (25, "the library has no root of a number below 0")
            , (29, "the library has no pair of a number below 0") ] \(n, sentence) -> sentenceOf n sout sentence
      forM_ [22, 26, 30] \n -> verdictOf n sout `shouldBe` "proved"
      forM_ [23, 27, 31] \n -> refutedAt n sout

    it "refuses by name a REFUSE whose type nothing around it fixes, as unknown" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver", "z3", refuseNoSortFixture]
      code `shouldBe` ExitFailure 3
      forM_ [16, 17] \n -> do
        verdictOf n sout `shouldBe` "unknown"
        unwords (rowFor n sout) `shouldSatisfy` ("out of fragment: EQUALS between two values whose type cannot be told" `isInfixOf`)

    it "reports a REFUSE as unknown in --json too, with the sentence as the reason and no witness" $ withZ3 $ do
      Output _ sout _ <- runL4 bin ["prove", "--solver", "z3", "--json", refusePositionsFixture]
      let rs = jsonRecords sout
      jsonAt ["verdict"] (recordAt 89 rs) `shouldBe` Aeson.String (T.pack "unknown")
      jsonAt ["witness"] (recordAt 89 rs) `shouldBe` Aeson.Null
      case jsonAt ["reason"] (recordAt 89 rs) of
        Aeson.String t -> T.unpack t `shouldSatisfy` ("negative in an if" `isInfixOf`)
        other -> expectationFailure ("no reason: " <> show other)
      jsonAt ["verdict"] (recordAt 90 rs) `shouldBe` Aeson.String (T.pack "proved")

    -- An arm that is a REFUSE keeps what the other arm builds (finding of the adversarial passes, 2026-12-19): a record built by a known
    -- constructor in one arm of an IF, a BRANCH, a CONSIDER or a LET and a REFUSE written in the other (or in a local it names) is read field by field, so a field that
    -- does not divide is proved where the claim keeps away from the refusal. Before, such a claim was an ENCODING DEFECT.
    it "keeps the fields of the record an arm builds where the other arm is a REFUSE, in an IF, a BRANCH, a CONSIDER, a LET and a WHERE" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver", "z3", refuseFieldsFixture]
      code `shouldBe` ExitFailure 2
      forM_ [74 .. 82] \n -> do
        verdictOf n sout `shouldBe` "proved"
        unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agreed at " `isInfixOf`)
      forM_ [83, 84] \n -> do
        verdictOf n sout `shouldBe` "unknown"
        unwords (rowFor n sout) `shouldSatisfy` ("is refused, not decided, at" `isInfixOf`)
      verdictOf 85 sout `shouldBe` "refuted"
      sout `shouldNotSatisfy` ("ENCODING DEFECT" `isInfixOf`)

    -- the limit that remains, which the page, the help and the spec say: a record, or a JUST, whose field or payload can raise or refuse,
    -- returned from a rule or passed to one, of which the claim reads another field or only the head
    it "still reports as an ENCODING DEFECT a record or a JUST that a rule returns or is given, whose field can raise or refuse, read in part" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver", "z3", recordReadWholeFixture]
      code `shouldBe` ExitFailure 4
      forM_ [34 .. 39] \n -> do
        verdictOf n sout `shouldBe` "ENCODING"
        unwords (rowFor n sout) `shouldSatisfy` ("but the evaluator says it holds there; where a record is read whole this is the known case in the limits" `isInfixOf`)

    -- A REFUSE or a NOTHING under an IF, in a local, passed to a rule or compared with a value whose type is fixed gets that type: the
    -- value of the local is bound by name, as any local's is, and the use that tells the type rewrites the binding (the first version
    -- wrote the value where it is used, which a chain of locals made as long as 2 to the power of the chain: the test after this one)
    it "reads a local that is an IF of a REFUSE and a NOTHING where the type is fixed by a parameter or by the other side of an EQUALS" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver", "z3", refuseLocalSortFixture]
      code `shouldBe` ExitFailure 3
      forM_ [(38, "inline"), (39, "local"), (40, "let")] \(n, sentence) -> do
        verdictOf n sout `shouldBe` "unknown"
        unwords (rowFor n sout) `shouldSatisfy` ("is refused, not decided, at" `isInfixOf`)
        unwords (rowFor n sout) `shouldSatisfy` ((": The model refuses to answer: " <> sentence) `isInfixOf`)
      forM_ [41, 42, 43] \n -> verdictOf n sout `shouldBe` "proved"
      sout `shouldNotSatisfy` ("whose type cannot be told" `isInfixOf`)

    -- A chain of locals whose type is told only by the claim, each an IF of the one before (used twice) and a NOTHING, is as long as the chain
    -- (the script is 4,623 characters for 14 locals and 9,103 for 30), and the heap is capped at 300 MB so that a version that doubles at each
    -- local stops at once and does not take the host's memory: 14 locals was proved, 18 was "too large to send to a solver" at about 580 MB,
    -- 20 took 2 GB (measured 2026-12-19 on the version that wrote the value at each use)
    it "reads a chain of 14, 20 and 30 locals of a type that only the claim tells, in a script as long as the chain, in a heap of 300 MB" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver", "z3", refuseLocalChainFixture, "+RTS", "-M300m", "-RTS"]
      code `shouldBe` ExitFailure 3
      forM_ [12, 29, 52] \n -> verdictOf n sout `shouldBe` "proved"
      verdictOf 85 sout `shouldBe` "unknown"
      unwords (rowFor 85 sout) `shouldSatisfy` ("is refused, not decided, at" `isInfixOf`)
      unwords (rowFor 85 sout) `shouldSatisfy` (": The model refuses to answer: w0" `isInfixOf`)
      sout `shouldNotSatisfy` ("too large to send to a solver" `isInfixOf`)
      withSystemTempDirectory "l4-prove-smt" \dir -> do
        Output code' _ _ <- runL4 bin ["prove", refuseLocalChainFixture, "--emit-smt", dir, "+RTS", "-M300m", "-RTS"]
        code' `shouldBe` ExitSuccess
        forM_ [12, 29, 52, 85 :: Int] \n -> do
          script <- readFile (dir </> ("refuse-local-chain-" <> show n <> "-1.smt2"))
          length script `shouldSatisfy` (< 20000)

    -- the placeholder of a sort that is a datatype with fields is one constant, named where it is used: a record nested 22 levels deep
    -- with two fields at each took 1.9 GB before (the builder's measurement on the commit before the fix), and now the script is
    -- 3,979 characters (5,131 at 30 levels); l4's own process takes about 67 MiB at either depth, and z3 is a separate process
    -- (538 MiB at 22 levels, 1.14 GiB at 30 in the default 10 s), so the test pins the size of the script and not the memory
    it "writes the placeholder of a record nested 22 and 30 levels deep once, and the script is the size of the levels" $
      forM_ [(placeholderDeep22Fixture, "placeholder-deep22-106-1.smt2"), (placeholderDeep30Fixture, "placeholder-deep30-138-1.smt2")] \(fixture, file) ->
        withSystemTempDirectory "l4-prove-smt" \dir -> do
          Output code _ _ <- runL4 bin ["prove", fixture, "--emit-smt", dir]
          code `shouldBe` ExitSuccess
          script <- readFile (dir </> file)
          length script `shouldSatisfy` (< 20000)

    it "reads a REFUSE of a record nested 22 levels deep as a point that is not decided" $ withZ3 $ do
      Output _ sout _ <- runL4 bin ["prove", "--solver", "z3", placeholderDeep22Fixture]
      verdictOf 106 sout `shouldBe` "unknown"
      unwords (rowFor 106 sout) `shouldSatisfy` ("is refused, not decided, at" `isInfixOf`)

    -- the net under the lowering's laziness: a solver that says "unsat" to everything stands for an encoding that counts a REFUSE as
    -- defined, and the evaluator's check of the proof must find the point at which it refuses, in each position
    it "reports as an ENCODING DEFECT a refusal at a sample point where the solver said the claim was proved, in each position" $
      withStubSolvers [("z3", stubUnsat)] \_ env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", refusePositionsFixture]
        code `shouldBe` ExitFailure 4
        forM_ [ (89, "negative in an if"), (93, "negative in a branch"), (97, "negative in a consider")
              , (101, "negative in a where"), (105, "negative in a let"), (109, "negative in an operand")
              , (113, "negative in an argument"), (117, "never answers") ] \(n, sentence) -> do
          verdictOf n sout `shouldBe` "ENCODING"
          unwords (rowFor n sout) `shouldSatisfy` ("the evaluator refuses: The model refuses to answer: " `isInfixOf`)
          unwords (rowFor n sout) `shouldSatisfy` (sentence `isInfixOf`)
        -- the controls, where the evaluator never reaches a REFUSE, stay proved
        forM_ [120, 121, 122, 123, 124] \n -> verdictOf n sout `shouldBe` "proved"

    -- `l4 coverage` and the Catala witness gate lower through `lowerAtoms`, which does not read a REFUSE:
    -- what they report is what it was before `l4 prove` read one
    it "leaves `l4 coverage` and the Catala witness gate refusing a REFUSE, in each of three shapes" $ do
      Output code sout _ <- runL4 bin ["coverage", refuseCoverageFixture, "--all"]
      code `shouldBe` ExitFailure 2
      forM_ ["no answer at all", "refused in the condition", "bare", "with an input", "fee with an input", "fee refused in the condition", "fee bare"] \decision ->
        sout `shouldSatisfy` (("Decision `" <> decision <> "`") `isInfixOf`)
      length (filter ("NOT COVERED: out of fragment: this kind of expression." `isInfixOf`) (lines sout)) `shouldBe` 7
      Output code' _ serr <- runL4 bin ["export", "catala", refuseCoverageFixture]
      code' `shouldBe` ExitFailure 1
      forM_ ["fee with an input", "fee refused in the condition", "fee bare"] \decision ->
        serr `shouldSatisfy` (("no witness gate for `" <> decision <> "` (out of fragment: this kind of expression); its ladder keeps the exhaustive grid") `isInfixOf`)

  -- MAYBE of a sort the prover reads is a datatype of NOTHING and JUST of a value, one for each sort it is asked of: an input, a
  -- field, a rule's answer or an argument can be one, CONSIDER matches NOTHING and JUST, and EQUALS compares two as the evaluator does.
  describe "MAYBE" $ do
    it "proves and refutes over a MAYBE of a number, a date, a choice, a record and a MAYBE, with the evaluator agreeing" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver", "z3", maybeFixture]
      code `shouldBe` ExitFailure 2
      forM_ [118, 120, 121, 125, 126, 128, 131, 132, 136, 139, 141, 144, 146, 148, 149, 150, 152, 154, 155, 158] \n -> do
        verdictOf n sout `shouldBe` "proved"
        unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agreed at " `isInfixOf`)
      forM_ [119, 123, 124, 130, 133, 135, 140, 151] \n -> do
        verdictOf n sout `shouldBe` "refuted"
        unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agrees: the assertion is FALSE there" `isInfixOf`)
      sout `shouldNotSatisfy` ("ENCODING DEFECT" `isInfixOf`)

    it "keeps the spot check's point limit for a MAYBE input" $ withZ3 $ do
      Output _ sout _ <- runL4 bin ["prove", "--solver", "z3", maybeFixture]
      unwords (rowFor 118 sout) `shouldSatisfy` ("the evaluator agreed at 64 sample points" `isInfixOf`)

    it "reads a JUST that holds a date as a real date, as it reads an input that is one" $ withZ3 $ do
      Output _ sout _ <- runL4 bin ["prove", "--solver", "z3", maybeFixture]
      verdictOf 121 sout `shouldBe` "proved"

    it "refutes at NOTHING and at JUST with the evaluator's agreement, and prints each as L4" $ withZ3 $ do
      Output _ sout _ <- runL4 bin ["prove", "--solver", "z3", maybeFixture]
      unwords (rowFor 123 sout) `shouldSatisfy` ("counterexample: m = JUST OF " `isInfixOf`)
      unwords (rowFor 124 sout) `shouldSatisfy` ("counterexample: m = NOTHING" `isInfixOf`)
      unwords (rowFor 130 sout) `shouldSatisfy` ("counterexample: i = JUST OF (Item OF " `isInfixOf`)

    it "writes the counterexample of a JUST and of a NOTHING in --json: the JUST's one value in a list, and NOTHING with no fields" $ withZ3 $ do
      Output _ sout _ <- runL4 bin ["prove", "--solver", "z3", "--json", maybeFixture]
      let rs = jsonRecords sout
          valueOfInput r = jsonAt ["value"] (case jsonAt ["witness"] r of
            Aeson.Array xs | (x : _) <- toList xs -> x
            _ -> Aeson.Null)
      case valueOfInput (recordAt 123 rs) of
        v@(Aeson.Object _) -> do
          jsonAt ["constructor"] v `shouldBe` Aeson.String (T.pack "JUST")
          case jsonAt ["fields"] v of
            Aeson.Array xs -> length xs `shouldBe` 1
            other -> expectationFailure ("JUST has no list of fields: " <> show other)
        other -> expectationFailure ("no value: " <> show other)
      let nothing = valueOfInput (recordAt 124 rs)
      jsonAt ["constructor"] nothing `shouldBe` Aeson.String (T.pack "NOTHING")
      jsonAt ["fields"] nothing `shouldBe` Aeson.Null

    it "refutes a CONSIDER that has no branch for NOTHING, and the evaluator agrees that it raises" $ withZ3 $ do
      Output _ sout _ <- runL4 bin ["prove", "--solver", "z3", maybeFixture]
      verdictOf 127 sout `shouldBe` "refuted"
      unwords (rowFor 127 sout) `shouldSatisfy` ("counterexample: m = NOTHING" `isInfixOf`)
      unwords (rowFor 127 sout) `shouldSatisfy` ("the evaluator agrees: the assertion raises there" `isInfixOf`)

    it "reproduces the counterexample it prints under `l4 run`" $ withZ3 $ do
      Output _ sout _ <- runL4 bin ["prove", "--solver", "z3", maybeFixture]
      let value = valueAfter "counterexample: i = " (unwords (rowFor 130 sout))
      value `shouldSatisfy` ("JUST OF " `isPrefixOf`)
      rules <- T.unpack . TE.decodeUtf8 <$> BS.readFile maybeFixture
      withSystemTempDirectory "l4-prove-maybe" \dir -> do
        let file = dir </> "replay.l4"
            ruleText = unlines (takeWhile (not . ("\167" `isPrefixOf`)) (lines rules))
        BS.writeFile file (TE.encodeUtf8 (T.pack (ruleText <> "#EVAL `price or zero` (" <> value <> ") AT LEAST 0\n")))
        Output code rout _ <- runL4 bin ["run", file]
        code `shouldBe` ExitSuccess
        rout `shouldSatisfy` ("FALSE" `isInfixOf`)

    it "reads a JUST of a REFUSE as a point that is not decided, and NOTHING and a REFUSE of a MAYBE as MAYBE" $ withZ3 $ do
      Output _ sout _ <- runL4 bin ["prove", "--solver", "z3", maybeFixture]
      forM_ [(143, "negative inside a JUST"), (145, "no maybe for a negative")] \(n, sentence) -> do
        verdictOf n sout `shouldBe` "unknown"
        unwords (rowFor n sout) `shouldSatisfy` ("is refused, not decided, at" `isInfixOf`)
        unwords (rowFor n sout) `shouldSatisfy` ((": The model refuses to answer: " <> sentence) `isInfixOf`)

    it "refuses by name a JUST of a value whose type nothing around it fixes" $ withZ3 $ do
      Output _ sout _ <- runL4 bin ["prove", "--solver", "z3", maybeFixture]
      verdictOf 137 sout `shouldBe` "unknown"
      unwords (rowFor 137 sout) `shouldSatisfy` ("out of fragment: a JUST of a value whose type cannot be told from where it is used" `isInfixOf`)

    it "gives a MAYBE NUMBER and a MAYBE DATE one datatype each, with constructors and selectors of their own" $
      withSystemTempDirectory "l4-prove-smt" \dir -> do
        Output code _ _ <- runL4 bin ["prove", maybeFixture, "--emit-smt", dir]
        code `shouldBe` ExitSuccess
        script <- readFile (dir </> "maybe-158-1.smt2")
        let words' = words (map (\c -> if c `elem` ("()" :: String) then ' ' else c) script)
        forM_ ["|l4.I1_xC_xJUST|", "|l4.I2_xC_xJUST|", "|l4.I1_xC_xNOTHING|", "|l4.I2_xC_xNOTHING|"] \sym ->
          length (filter (== sym) words') `shouldSatisfy` (>= 1)
        length (filter (== "declare-datatypes") words') `shouldBe` 2
        -- one declaration of each constructor: a symbol declared twice would be read as one
        length (filter (== "|l4.I1_xC_xJUST|") (takeWhile (/= "define-fun") (dropWhile (/= "declare-datatypes") (drop 1 (dropWhile (/= "declare-datatypes") words'))))) `shouldBe` 1

    -- a solver that says "unsat" to everything stands for an encoding that proves too much: the evaluator's check must reach
    -- NOTHING, and JUST of a number, of a number the rule writes and of a date the rule writes
    it "checks a proof at NOTHING and at JUST of each kind of value, against a solver that says unsat to everything" $
      withStubSolvers [("z3", stubUnsat)] \_ env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", maybeSamplesFixture]
        code `shouldBe` ExitFailure 4
        forM_ [ (7, "at m = NOTHING"), (8, "at m = JUST OF 0"), (9, "at m = JUST OF 5000")
              , (10, "at d = NOTHING"), (11, "at d = JUST OF (DATE_FROM_DMY OF 29, 2, 2020)") ] \(n, point) -> do
          verdictOf n sout `shouldBe` "ENCODING"
          unwords (rowFor n sout) `shouldSatisfy` ((point <> " the evaluator says it is FALSE") `isInfixOf`)

    it "leaves `l4 coverage` and the Catala witness gate refusing MAYBE, NOTHING and JUST by name" $ do
      Output code sout _ <- runL4 bin ["coverage", maybeCoverageFixture, "--all"]
      code `shouldBe` ExitFailure 3
      sout `shouldSatisfy` ("Decision `fee for a maybe`  (maybe-coverage.l4:4:1-9:16)\n  NOT COVERED: out of fragment: the parametric type `MAYBE`." `isInfixOf`)
      sout `shouldSatisfy` ("NOT COVERED: out of fragment: a call to `JUST`." `isInfixOf`)
      Output _ _ serr <- runL4 bin ["export", "catala", maybeCoverageFixture]
      serr `shouldSatisfy` ("no witness gate for `fee for a maybe` (out of fragment: the parametric type `MAYBE`); its ladder keeps the exhaustive grid" `isInfixOf`)
      serr `shouldSatisfy` ("no witness gate for `fee by a built maybe` (out of fragment: a call to `JUST`); its ladder keeps the exhaustive grid" `isInfixOf`)

  -- A type of one's own that takes parameters (`DECLARE Pair a b HAS ...`, `DECLARE Option a IS ONE OF ...`) is a datatype at each instance
  -- the file uses, with the parameters in its fields: two instances of one type are two datatypes, and a constructor with no fields is
  -- the instance its position says.
  describe "a type that takes parameters" $ do
    it "proves and refutes over each instance of a record, an enumeration and a type that holds itself, with the evaluator agreeing" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver", "z3", parametricFixture]
      code `shouldBe` ExitFailure 2
      forM_ [97, 99, 101, 102, 103, 105, 107, 108, 109, 110, 112, 114, 117] \n -> do
        verdictOf n sout `shouldBe` "proved"
        unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agreed at " `isInfixOf`)
      forM_ [98, 100, 104, 106, 113] \n -> do
        verdictOf n sout `shouldBe` "refuted"
        unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agrees: the assertion is FALSE there" `isInfixOf`)
      sout `shouldNotSatisfy` ("ENCODING DEFECT" `isInfixOf`)

    it "keeps a Pair OF NUMBER, BOOLEAN and a Pair OF BOOLEAN, NUMBER apart in one claim, each field its own" $ withZ3 $ do
      Output _ sout _ <- runL4 bin ["prove", "--solver", "z3", parametricFixture]
      verdictOf 97 sout `shouldBe` "proved"
      verdictOf 98 sout `shouldBe` "refuted"
      unwords (rowFor 98 sout) `shouldSatisfy` ("counterexample: p = Pair OF " `isInfixOf`)

    it "gives each instance one datatype, with constructors and selectors of its own" $
      withSystemTempDirectory "l4-prove-smt" \dir -> do
        Output code _ _ <- runL4 bin ["prove", parametricFixture, "--emit-smt", dir]
        code `shouldBe` ExitSuccess
        script <- readFile (dir </> "parametric-97-1.smt2")
        let words' = words (map (\c -> if c `elem` ("()" :: String) then ' ' else c) script)
            declared = takeWhile (/= "define-fun") (drop 1 (dropWhile (/= "declare-datatypes") words'))
            selectors = [ w | w <- declared, "_xF_x" `isInfixOf` w ]
        length selectors `shouldBe` 4
        length (nubString selectors) `shouldBe` 4
        length (filter (== "declare-datatypes") words') `shouldBe` 1

    it "reads a constructor with no fields as the instance its position says, and refuses by name where nothing does" $ withZ3 $ do
      Output _ sout _ <- runL4 bin ["prove", "--solver", "z3", parametricFixture]
      verdictOf 108 sout `shouldBe` "proved"
      verdictOf 116 sout `shouldBe` "unknown"
      unwords (rowFor 116 sout) `shouldSatisfy` ("out of fragment: EQUALS between two values whose type cannot be told" `isInfixOf`)

    it "names the instance of a type that takes parameters and holds itself, with the arguments it was given" $ withZ3 $ do
      Output _ sout _ <- runL4 bin ["prove", "--solver", "z3", parametricLoopFixture]
      verdictOf 11 sout `shouldBe` "unknown"
      unwords (rowFor 11 sout) `shouldSatisfy` ("the type `Loop OF NUMBER` contains itself and has no other form" `isInfixOf`)
      unwords (rowFor 12 sout) `shouldSatisfy` ("the type `Loop OF (MAYBE OF BOOLEAN)` contains itself and has no other form" `isInfixOf`)

    it "refuses by name a type that holds an instance of itself with a bigger parameter at each step" $ withZ3 $ do
      Output _ sout _ <- runL4 bin ["prove", "--solver", "z3", parametricFixture]
      verdictOf 115 sout `shouldBe` "unknown"
      unwords (rowFor 115 sout) `shouldSatisfy` ("out of fragment: more than 128 instances of types that take a parameter" `isInfixOf`)

    it "reads a REFUSE in a field's place as a point that is not decided, and a date inside an instance as a real date" $ withZ3 $ do
      Output _ sout _ <- runL4 bin ["prove", "--solver", "z3", parametricFixture]
      verdictOf 111 sout `shouldBe` "unknown"
      unwords (rowFor 111 sout) `shouldSatisfy` ("is refused, not decided, at" `isInfixOf`)
      unwords (rowFor 111 sout) `shouldSatisfy` ((": The model refuses to answer: no option below 0") `isInfixOf`)
      verdictOf 117 sout `shouldBe` "proved"

    it "refuses by name a constructor with fields whose arguments do not say a parameter, and a prelude rule over a list" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver", "z3", parametricRefusedFixture]
      code `shouldBe` ExitFailure 3
      verdictOf 20 sout `shouldBe` "unknown"
      unwords (rowFor 20 sout) `shouldSatisfy` ("out of fragment: the type arguments of `Either2` cannot be told from what `Left2` is built from" `isInfixOf`)
      verdictOf 21 sout `shouldBe` "unknown"
      unwords (rowFor 21 sout) `shouldSatisfy` ("out of fragment: LIST" `isInfixOf`)

    it "reproduces the counterexample it prints under `l4 run`" $ withZ3 $ do
      Output _ sout _ <- runL4 bin ["prove", "--solver", "z3", parametricFixture]
      let value = valueAfter "counterexample: p = " (unwords (rowFor 100 sout))
      value `shouldSatisfy` ("Pair OF " `isPrefixOf`)
      rules <- T.unpack . TE.decodeUtf8 <$> BS.readFile parametricFixture
      withSystemTempDirectory "l4-prove-param" \dir -> do
        let file = dir </> "replay.l4"
            ruleText = unlines (takeWhile (not . ("\167" `isPrefixOf`)) (lines rules))
        BS.writeFile file (TE.encodeUtf8 (T.pack (ruleText <> "#EVAL `first of a pair` (" <> value <> ") AT LEAST 0\n")))
        Output code rout _ <- runL4 bin ["run", file]
        code `shouldBe` ExitSuccess
        rout `shouldSatisfy` ("FALSE" `isInfixOf`)

    it "checks a proof at each constructor of an instance, and at the values inside, against a solver that says unsat to everything" $
      withStubSolvers [("z3", stubUnsat)] \_ env -> do
        Output code sout _ <- runL4WithEnv (Just env) bin ["prove", parametricSamplesFixture]
        code `shouldBe` ExitFailure 4
        forM_ [ (15, "at o = Absent"), (16, "at o = Present OF 5000")
              , (17, "at p = Pair OF 5000, FALSE"), (18, "at p = Pair OF 0, TRUE") ] \(n, point) -> do
          verdictOf n sout `shouldBe` "ENCODING"
          unwords (rowFor n sout) `shouldSatisfy` ((point <> " the evaluator says it is FALSE") `isInfixOf`)

    it "leaves `l4 coverage` and the Catala witness gate refusing a type that takes parameters by name" $ do
      Output code sout _ <- runL4 bin ["coverage", parametricCoverageFixture, "--all"]
      code `shouldBe` ExitFailure 3
      length (filter ("NOT COVERED: out of fragment: the parametric type `Pair`." `isInfixOf`) (lines sout)) `shouldBe` 3
      Output _ _ serr <- runL4 bin ["export", "catala", parametricCoverageFixture]
      forM_ ["fee for a pair", "fee by a built pair"] \decision ->
        serr `shouldSatisfy` (("no witness gate for `" <> decision <> "` (out of fragment: the parametric type `Pair`); its ladder keeps the exhaustive grid") `isInfixOf`)

  -- A rule that is defined for any type (`GIVEN a IS A TYPE`, as the prelude's `isJust` and `fromMaybe` are) is read at each type a call
  -- gives it, each a rule of its own in the script: the types are found from the arguments.
  describe "a rule that is defined for any type" $ do
    it "reads the prelude's isJust and fromMaybe, and a rule of one's own, at each type a call gives them, with the evaluator agreeing" $ withZ3 $ do
      Output code sout _ <- runL4 bin ["prove", "--solver", "z3", polymorphicFixture]
      code `shouldBe` ExitFailure 2
      forM_ [51, 53, 54, 56, 57, 58, 59, 61] \n -> do
        verdictOf n sout `shouldBe` "proved"
        unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agreed at " `isInfixOf`)
      forM_ [52, 55] \n -> do
        verdictOf n sout `shouldBe` "refuted"
        unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agrees: the assertion is FALSE there" `isInfixOf`)
      sout `shouldNotSatisfy` ("ENCODING DEFECT" `isInfixOf`)

    it "writes a call at two types as two rules, each defined once" $
      withSystemTempDirectory "l4-prove-smt" \dir -> do
        Output code _ _ <- runL4 bin ["prove", polymorphicFixture, "--emit-smt", dir]
        code `shouldBe` ExitSuccess
        script <- readFile (dir </> "polymorphic-57-1.smt2")
        let words' = words (map (\c -> if c `elem` ("()" :: String) then ' ' else c) script)
            definedTwice sym = length [ () | ("define-fun", w) <- zip words' (drop 1 words'), w == sym ]
        definedTwice "|l4_same#i1|" `shouldBe` 1
        definedTwice "|l4_same#i2|" `shouldBe` 1

    it "refuses by name a call whose arguments do not say the type, as unknown" $ withZ3 $ do
      Output _ sout _ <- runL4 bin ["prove", "--solver", "z3", polymorphicFixture]
      verdictOf 62 sout `shouldBe` "unknown"
      unwords (rowFor 62 sout) `shouldSatisfy` ("out of fragment: the types of the polymorphic definition `isNothing` cannot be told from what it is called with" `isInfixOf`)

    it "gives a REFUSE passed to a rule of any type the type of the other argument" $ withZ3 $ do
      Output _ sout _ <- runL4 bin ["prove", "--solver", "z3", polymorphicFixture]
      verdictOf 60 sout `shouldBe` "unknown"
      unwords (rowFor 60 sout) `shouldSatisfy` ("The model refuses to answer: no default for NOTHING" `isInfixOf`)
      verdictOf 61 sout `shouldBe` "proved"

    it "leaves `l4 coverage` and the Catala witness gate refusing a call to a rule of any type by name" $ do
      Output code sout _ <- runL4 bin ["coverage", polymorphicCoverageFixture, "--all"]
      code `shouldBe` ExitFailure 3
      length (filter ("NOT COVERED: out of fragment: the polymorphic definition `same`." `isInfixOf`) (lines sout)) `shouldBe` 2
      Output _ _ serr <- runL4 bin ["export", "catala", polymorphicCoverageFixture]
      serr `shouldSatisfy` ("no witness gate for `fee for a number` (out of fragment: the polymorphic definition `same`); its ladder keeps the exhaustive grid" `isInfixOf`)

  -- A script that reads no day number is the script it was: the text `--emit-smt` writes for
  -- dates-order.l4:14 is the text the previous release wrote (committed beside, expected-scripts; the
  -- 19 scripts of that fixture were compared byte for byte with an installed build from before day
  -- numbers on 2026-12-18), and no script of dates-calendar holds a symbol of day numbers.
  it "leaves a script that reads no day number as it was: the whole text of one, and the symbols of day numbers in none of another" $
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      Output _ _ _ <- runL4 bin ["prove", datesOrderFixture, "--emit-smt", dir]
      script <- readFile (dir </> "dates-order-14-1.smt2")
      expected <- readFile expectedOrderScript
      script `shouldBe` expected
      Output _ _ _ <- runL4 bin ["prove", datesCalendarFixture, "--emit-smt", dir]
      calendar <- readFile (dir </> "dates-calendar-13-1.smt2")
      forM_ ["l4.civil", "l4.serialI", "l4.dfcI"] \symbol -> calendar `shouldNotSatisfy` (symbol `isInfixOf`)

  -- `l4 prove` and `l4 coverage` read a day number, and a file that has one built-in and nothing else that is a DATE shows it: the
  -- decision is covered, and the conditions that the built-in makes impossible (a date made from a number is equal to itself) are
  -- proved so. The Catala witness gate refuses each by name: that is pinned below, in the test of the gate.
  it "reads DATE_FROM_SERIAL and DATE_SERIAL in `l4 coverage`, each alone" $ withZ3 $
    forM_ [ (datesCoverageFromSerialFixture, "from only", "(DATE_FROM_SERIAL OF n) EQUALS (DATE_FROM_SERIAL OF n)", "1 witnessed, 1 proved impossible")
          , (datesCoverageSerialFixture, "ser only", "(DATE_SERIAL OF (DATE_FROM_DMY OF 1, 1, 2000)) AT LEAST 1", "2 witnessed, 2 proved impossible") ] \(fixture, decision, cover, buckets) -> do
      Output code soutRaw _ <- runL4 bin ["coverage", fixture, "--all"]
      let sout = filter (/= '\r') soutRaw
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` (("Decision `" <> decision <> "`") `isInfixOf`)
      sout `shouldSatisfy` ((cover <> "  ") `isInfixOf`)
      sout `shouldSatisfy` ((buckets <> ", none undecided") `isInfixOf`)
      sout `shouldSatisfy` ("every decision at leaf level; nothing skipped" `isInfixOf`)

  -- The Catala witness gate shares that lowering (`lowerAtoms`), and refuses a DATE and each day-number
  -- built-in by name, which `l4 coverage` no longer does for a DATE or a day number: each ladder keeps the exhaustive grid and the gate
  -- says why. (The Catala lowering has no counterpart for a day number, so the export of the second file then fails,
  -- after the gate has run and said so, and has none for DATE_FROM_DMY, the form a witness date is written in.)
  -- The words, the standard output and the exit status of the export are those of the `l4` build before `l4 coverage`
  -- read a DATE, for each of 23 files (compared 2026-12-19: the amendment of 2026-12-19 on `l4 coverage` reading dates,
  -- under R-V7 of the verification spec, lists them).
  it "leaves the Catala witness gate refusing a DATE and each day-number built-in, and keeping the exhaustive grid" $ do
    Output code _ serr <- runL4 bin ["export", "catala", datesCatalaGateFixture]
    code `shouldBe` ExitSuccess
    serr `shouldSatisfy` ("no witness gate for `rate by year` (out of fragment: DATE); its ladder keeps the exhaustive grid" `isInfixOf`)
    -- a ladder over the order of a date and two dates written as the library's YMD
    Output codeO _ serrO <- runL4 bin ["export", "catala", datesCatalaGateOrderFixture]
    codeO `shouldBe` ExitSuccess
    serrO `shouldSatisfy` ("no witness gate for `rate by date` (out of fragment: DATE); its ladder keeps the exhaustive grid" `isInfixOf`)
    Output code' _ serr' <- runL4 bin ["export", "catala", datesCatalaGateSerialFixture]
    code' `shouldBe` ExitFailure 1
    forM_ [("fee by day number", "DATE_SERIAL"), ("fee by date of a day number", "DATE_FROM_SERIAL")] \(decision, builtin) ->
      serr' `shouldSatisfy` (("no witness gate for `" <> decision <> "` (out of fragment: a call to `" <> builtin <> "`); its ladder keeps the exhaustive grid") `isInfixOf`)

  -- "Any number of arguments": a rule of one's own around DATE_FROM_SERIAL called at four and at five
  -- different day numbers in one assertion (the trap pins above call it at two). The false claims pin the
  -- day number, since z3 4.8.12 gave no answer to them over every day number (see the fixture).
  it "keeps four and five calls of a rule around DATE_FROM_SERIAL apart, at their own arguments" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", datesManyCallsFixture]
    code `shouldBe` ExitFailure 2
    forM_ [16, 25] \n -> verdictOf n sout `shouldBe` "proved"
    forM_ [19, 22] \n -> do
      verdictOf n sout `shouldBe` "refuted"
      unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agrees: the assertion is FALSE there" `isInfixOf`)

  -- A refusal the lowering did not model is an encoding defect, like any other disagreement of the two
  -- oracles. A stub solver says what a defective encoding would: that the assertion is FALSE (defined,
  -- goal false) at a point where the evaluator refuses (the replay of a counterexample, `refuses there`),
  -- and that the assertion is proved when the evaluator refuses at a sample point (the spot check of a
  -- proof). Two more branches have no test: the check that the premises can hold, where the evaluator
  -- refuses at the point a solver gives for the premises (`says the premises hold at ... but the evaluator
  -- refuses there`) or at the point a proof's own check picks. Each is reached only after the sample points
  -- have all evaluated TRUE, and a stub solver that answers only for the premises point, on a premises
  -- that no sample point meets and that refuse where the solver says, is the contrivance this test avoids.
  it "reports as an ENCODING DEFECT a refusal where the solver said the assertion was defined, or proved" $ do
    withStubSolvers [("z3", Says "sat\n((|l4_n| (- 1.0)) (|l4.defined| true) (|l4.goal| false))" 0)] \_ env -> do
      Output code sout _ <- runL4WithEnv (Just env) bin ["prove", "--solver", "z3", refuseImportedFixture]
      code `shouldBe` ExitFailure 4
      verdictOf 10 sout `shouldBe` "ENCODING"
      unwords (rowFor 10 sout) `shouldSatisfy` ("the solver says the assertion is FALSE at n = -1, but the evaluator refuses there: " `isInfixOf`)
    withStubSolvers [("z3", stubUnsat)] \_ env -> do
      Output code sout _ <- runL4WithEnv (Just env) bin ["prove", "--solver", "z3", refuseImportedFixture]
      code `shouldBe` ExitFailure 4
      verdictOf 10 sout `shouldBe` "ENCODING"
      unwords (rowFor 10 sout) `shouldSatisfy` ("the solver proved it, but at " `isInfixOf`)
      unwords (rowFor 10 sout) `shouldSatisfy` ("the evaluator refuses: The model refuses to answer: no such date" `isInfixOf`)

  -- `Date` goes through `Months since year start to days`, which calls itself once for each month
  -- before the one asked for, and is lowered in closed form only where the definitions it reaches
  -- are the library's: by their printed text, and by what each name in them is bound to. A copy under
  -- another module name is; a copy with one change, which still reaches that rule, is refused as
  -- recursion, by name.
  it "knows the library's `Date` by what it says and not by the module it is in, and refuses, as recursion, a copy with a definition changed or standing in for another" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", datesOwnSameFixture]
    code `shouldBe` ExitFailure 2
    verdictOf 7 sout `shouldBe` "proved"
    verdictOf 9 sout `shouldBe` "refuted"
    Output code' sout' _ <- runL4 bin ["prove", "--solver", "z3", datesOwnEditedFixture]
    code' `shouldBe` ExitFailure 3
    verdictOf 7 sout' `shouldBe` "unknown"
    unwords (rowFor 7 sout') `shouldSatisfy` ("out of fragment: recursion in `Months since year start to days`" `isInfixOf`)
    -- and so is a copy whose five definitions are the library's but one of them (`Months in a year`)
    -- is an ASSUME of a number: it is not a definition, so what each definition reaches does not
    -- check it, and the five must all be reached
    Output code'' sout'' _ <- runL4 bin ["prove", "--solver", "z3", datesOwnAssumedFixture]
    code'' `shouldBe` ExitFailure 3
    verdictOf 7 sout'' `shouldBe` "unknown"
    unwords (rowFor 7 sout'') `shouldSatisfy` ("out of fragment: recursion in `Months since year start to days`" `isInfixOf`)

  it "declares dates in a script that reaches one, and asserts that each date the solver chooses is a real one" $
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      Output code _ _ <- runL4 bin ["prove", datesCalendarFixture, "--emit-smt", dir]
      code `shouldBe` ExitSuccess
      script <- readFile (dir </> "dates-calendar-13-1.smt2")
      script `shouldSatisfy` ("(declare-datatypes ((|l4.Date| 0))" `isInfixOf`)
      -- nothing bounds the year of a date the solver chooses
      script `shouldSatisfy` ("(assert (|l4.wfdate| |l4_d|))" `isInfixOf`)
      script `shouldNotSatisfy` ("1789" `isInfixOf`)
      script `shouldNotSatisfy` ("2150" `isInfixOf`)

  it "leaves a script that reaches no date as it was" $
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      Output _ _ _ <- runL4 bin ["prove", numbersFixture, "--emit-smt", dir]
      script <- readFile (dir </> "numbers-12-1.smt2")
      script `shouldNotSatisfy` ("l4.Date" `isInfixOf`)
      script `shouldNotSatisfy` ("l4.leap" `isInfixOf`)

  -- R-V5: a date that is not a date is the encoding's defect, and is never moved
  -- to the nearest date. The stub says the solver found 30 February 2020.
  it "reports a solver model that holds a date that is no date as an ENCODING DEFECT, and exits 4" $
    withStubSolvers [("z3", Says "sat\n((|l4_d| (|l4.mk| 30 2 2020)) (|l4.defined| true) (|l4.goal| false))" 0)] \_ env -> do
      Output code sout _ <- runL4WithEnv (Just env) bin ["prove", "--solver", "z3", datesCalendarFixture]
      code `shouldBe` ExitFailure 4
      verdictOf 13 sout `shouldBe` "ENCODING"
      unwords (rowFor 13 sout) `shouldSatisfy` ("not a date of the calendar" `isInfixOf`)

  it "reports a model of the premises that holds a date that is no date as an ENCODING DEFECT too" $
    withStubSolvers
      [ ("z3", ByPosition [("whether the premises of the #ASSERT at", Says "sat\n((|l4_d| (|l4.mk| 31 4 2020)))" 0)]
                          (Says "unsat\n(error \"cannot get value unless after a SAT or UNKNOWN response.\")" 0)) ] \_ env -> do
      Output _ sout _ <- runL4WithEnv (Just env) bin ["prove", "--solver", "z3", datesCalendarFixture]
      verdictOf 28 sout `shouldBe` "ENCODING"
      unwords (rowFor 28 sout) `shouldSatisfy` ("not a date of the calendar" `isInfixOf`)

  -- The comparison of two dates is not a built-in: daydate.l4 gives each
  -- comparison an overload at DATE that compares the day numbers of the two,
  -- and `l4 prove` reads a comparison of two day numbers as the comparison of
  -- the dates, by year, month and day.
  it "proves and refutes over the order of dates, which the evaluator agrees is the order of day numbers" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", datesOrderFixture]
    code `shouldBe` ExitFailure 2
    forM_ [14, 17, 20, 23, 26, 35, 38, 41, 49, 53] \n -> verdictOf n sout `shouldBe` "proved"
    forM_ [29, 32, 44] \n -> do
      verdictOf n sout `shouldBe` "refuted"
      unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agrees: the assertion is FALSE there" `isInfixOf`)
    sout `shouldSatisfy` ("coverage: 13 #ASSERT: 0 decided by evaluation, not re-proved; 13 obligations: 10 proved, 3 refuted, 0 unknown" `isInfixOf`)
    -- a rule of the file that builds a date inside a condition is not refused by the safety check
    unwords (rowFor 49 sout) `shouldSatisfy` ("proved" `isInfixOf`)
    -- a proof is checked at 64 points of three dates: the evaluator's own order
    unwords (rowFor 17 sout) `shouldSatisfy` ("the evaluator agreed at 64 sample points" `isInfixOf`)

  -- 4 U.S.C. § 2: the Fourth of July next after a State's admission.
  it "proves that the next Fourth of July is on or after the admission and in its year or the next, and refutes that two admissions in one year have one star day" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", datesS2Fixture]
    code `shouldBe` ExitFailure 2
    verdictOf 28 sout `shouldBe` "proved"
    verdictOf 31 sout `shouldBe` "proved"
    verdictOf 34 sout `shouldBe` "refuted"
    unwords (rowFor 34 sout) `shouldSatisfy` ("the evaluator agrees: the assertion is FALSE there" `isInfixOf`)
    sout `shouldSatisfy` ("coverage: 3 #ASSERT: 0 decided by evaluation, not re-proved; 3 obligations: 2 proved, 1 refuted, 0 unknown" `isInfixOf`)

  -- 4 U.S.C. § 120(b): the later of two periods' ends, and whether "until" includes the day.
  -- Line 36, that `add months` keeps the order of two dates, gave z3 4.8.12 no
  -- answer in 60 s until the dates of a script and the FLOORs and MODULOs beside
  -- them were written in the Ints; it now takes z3 4.8.12, 4.13.0 and 4.16.0
  -- under half a second, and the slowest of the fixture's, the refutation on line
  -- 27, takes 4.16.0 under 3 s of CPU time (measured 2026-12-18). The 60 s here is
  -- slack for a loaded machine.
  it "refutes that whether `until` includes the day never matters, and proves what `add months` keeps" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", "--timeout", "60", datesS120Fixture]
    code `shouldBe` ExitFailure 2
    verdictOf 27 sout `shouldBe` "refuted"
    unwords (rowFor 27 sout) `shouldSatisfy` ("the evaluator agrees: the assertion is FALSE there" `isInfixOf`)
    forM_ [30, 33, 36, 39, 42] \n -> verdictOf n sout `shouldBe` "proved"

  -- 26 CFR 1.6038-2(a)(3).
  it "proves that no date is on or after 31 December 1982 and before 31 December 1963" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", datesCfrFixture]
    code `shouldBe` ExitFailure 2
    verdictOf 9 sout `shouldBe` "proved"
    verdictOf 12 sout `shouldBe` "refuted"
    unwords (rowFor 12 sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)

  -- The evaluator took a month or a day of 2^63 or more through `fromInteger` to
  -- an Int, which wraps: 2^64 + 1 was 1, so DATE_FROM_DMY 1 18446744073709551617
  -- 2020 was 1 January 2020. The lowering says it raises, as it does for any
  -- month above 12, and now the evaluator does too.
  it "raises, and does not wrap, at a day or a month that no Int holds" $ do
    Output _ sout serr <- runL4 bin ["run", fixtureDir </> "date-from-dmy-wrap.l4"]
    let out = filter (/= '\r') (sout <> serr)
    forM_ [ "day=1, month=18446744073709551617, year=2020"
          , "day=18446744073709551617, month=1, year=2020"
          , "day=1, month=-18446744073709551615, year=2020" ] \invalid ->
      out `shouldSatisfy` (("DATE_FROM_DMY produced an invalid date from " <> invalid) `isInfixOf`)
    out `shouldNotSatisfy` ("DATE OF 1, 1, 2020" `isInfixOf`)
    out `shouldSatisfy` ("DATE OF 31, 12, 2020" `isInfixOf`)
    out `shouldSatisfy` ("DATE OF 1, 1, 100000000000000000000" `isInfixOf`)

  it "refutes at a day or a month that no Int holds, where the evaluator and the encoding agree that the call raises" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", datesWrapFixture]
    code `shouldBe` ExitFailure 2
    forM_ [13, 16, 19] \n -> do
      verdictOf n sout `shouldBe` "refuted"
      unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agrees: the assertion raises there: DATE_FROM_DMY produced an invalid date" `isInfixOf`)
      unwords (rowFor n sout) `shouldNotSatisfy` ("reads a record" `isInfixOf`)
    verdictOf 22 sout `shouldBe` "proved"
    sout `shouldNotSatisfy` ("ENCODING DEFECT" `isInfixOf`)

  -- Where a script reaches a date, a FLOOR of a quotient by a literal or a name
  -- for one, and a MODULO by one, are written in the Ints (with only the dates
  -- said in Ints, z3 4.8.12 gave no answer in 30 s on six of the date fixtures'
  -- obligation scripts); the two identities change neither a value nor where one
  -- raises, which these pin below zero and at numbers that are no whole number.
  it "writes FLOOR and MODULO by a whole number in the Ints where a script reaches a date, with the values and the raises as they were" $ withZ3 $ do
    Output code sout _ <- runL4 bin ["prove", "--solver", "z3", datesIntArithmeticFixture]
    code `shouldBe` ExitFailure 2
    forM_ [15, 18, 21, 24, 27] \n -> verdictOf n sout `shouldBe` "proved"
    forM_ [30, 33] \n -> do
      verdictOf n sout `shouldBe` "refuted"
      unwords (rowFor n sout) `shouldSatisfy` ("the evaluator agrees" `isInfixOf`)
    unwords (rowFor 30 sout) `shouldSatisfy` ("fractional number" `isInfixOf`)
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      Output _ _ _ <- runL4 bin ["prove", datesIntArithmeticFixture, "--emit-smt", dir]
      script <- readFile (dir </> "dates-int-arithmetic-15-1.smt2")
      script `shouldSatisfy` ("(div (to_int" `isInfixOf`)
      modulo <- readFile (dir </> "dates-int-arithmetic-18-1.smt2")
      modulo `shouldSatisfy` ("(mod (to_int" `isInfixOf`)
      -- a name for a number, `Months in a year`, is a number too
      twelve <- readFile (dir </> "dates-int-arithmetic-21-1.smt2")
      twelve `shouldSatisfy` ("(div (to_int" `isInfixOf`)
      twelve `shouldNotSatisfy` ("(to_int (/" `isInfixOf`)
    -- and so is it where `add months` of daydate.l4 reads it
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      Output _ _ _ <- runL4 bin ["prove", datesS120Fixture, "--emit-smt", dir]
      months <- readFile (dir </> "dates-s120-36-1.smt2")
      months `shouldSatisfy` ("(mod (to_int" `isInfixOf`)
      months `shouldSatisfy` ("(div (to_int" `isInfixOf`)
      months `shouldNotSatisfy` ("(to_int (/" `isInfixOf`)
    -- a script that reaches no date writes them as it did
    withSystemTempDirectory "l4-prove-smt" \dir -> do
      Output _ _ _ <- runL4 bin ["prove", integersFixture, "--emit-smt", dir]
      scripts <- listDirectory dir
      forM_ scripts \f -> do
        script <- readFile (dir </> f)
        script `shouldNotSatisfy` ("(div (to_int" `isInfixOf`)
        script `shouldNotSatisfy` ("(mod (to_int" `isInfixOf`)
