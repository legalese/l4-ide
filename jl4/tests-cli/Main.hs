-- | Black-box test suite for the @l4@ CLI.
--
-- Each test spawns the @l4@ binary as a subprocess (via cabal's
-- @build-tool-depends@ wiring) and asserts on exit code, stdout, stderr,
-- and — for JSON modes — the shape of the parsed envelope.
--
-- The goal is coverage of /observable behavior/: does @l4 run FILE@ do
-- what the user expects when the file is clean, has eval directives,
-- fails typechecking, or is empty?  Golden-text tests would be brittle
-- against small wording changes; this suite checks *structure* instead.
--
-- The one exception is 'RunConfigSpec', which runs inside the process: it
-- checks what @l4 run@ asks of the rules where the binary prints nothing that
-- would show it.
module Main where

import Control.Applicative ((<|>))
import Control.Concurrent (forkIO)
import Control.Concurrent.MVar (newEmptyMVar, putMVar, takeMVar)
import Control.Exception (IOException, finally, throwIO, try)
import Control.Monad (forM, forM_, unless, void, when)
import qualified Data.Char as Char
import Data.Foldable (toList, traverse_)
import Data.List (intercalate, isInfixOf, isPrefixOf, isSuffixOf, nub, tails)
import Data.Maybe (fromMaybe)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as BS8
import qualified Data.ByteString.Lazy.Char8 as BSL8
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import qualified Data.Aeson as Aeson
import Data.Aeson (Value(..), eitherDecode)
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.Aeson.Key as Key
import System.Directory
  ( canonicalizePath
  , copyFile
  , createDirectoryIfMissing
  , createFileLink
  , doesFileExist
  , emptyPermissions
  , findExecutable
  , getTemporaryDirectory
  , makeAbsolute
  , removeFile
  , removePathForcibly
  , setOwnerReadable
  , setOwnerSearchable
  , setOwnerWritable
  , setPermissions
  )
import System.Environment (getEnvironment, lookupEnv)
import System.Exit (ExitCode(..), exitFailure)
import System.FilePath ((<.>), (</>), takeDirectory, takeFileName)
import qualified System.Info as Info
import System.IO (Handle, hClose, hFlush, hSetBinaryMode)
import System.IO.Error (isPermissionError)
import System.Process
  ( CreateProcess(..)
  , StdStream(..)
  , createProcess
  , proc
  , readCreateProcessWithExitCode
  , terminateProcess
  , waitForProcess
  )
import System.Timeout (timeout)
import Test.Hspec
import Data.Aeson (toJSON)
import Data.Char (isDigit)
import System.IO (hPutStr)
import System.IO.Temp (withSystemTempDirectory)
import qualified Network.HTTP.Types as HTTP
import qualified Network.Wai as Wai
import Network.Wai.Handler.Warp (testWithApplication)
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef)
import qualified Language.LSP.Protocol.Types as LSP

import qualified RunConfigSpec
import CliTest.Common
import qualified CliTest.Coverage as Coverage
import qualified CliTest.Lts as Lts
import qualified CliTest.Prove as Prove
import qualified CliTest.Report as Report
import qualified CliTest.Verify as Verify

----------------------------------------------------------------------------
-- Locating the l4 binary
----------------------------------------------------------------------------

-- | Find the @l4@ binary to test against.
--
-- Priority:
--
-- 1. @L4_BIN@ environment variable (useful in CI and for manual runs).
-- 2. @cabal list-bin exe:l4@ output (when running under cabal).
-- 3. Walk up from the test binary's path to @dist-newstyle/.../l4@.
--
-- The result is always absolute: some tests run the binary from a different
-- working directory (to exercise the @l4 check main.l4@ invocation form), and a
-- relative binary path would not survive that.
locateL4Binary :: IO FilePath
locateL4Binary = makeAbsolute =<< locateL4Binary'

locateL4Binary' :: IO FilePath
locateL4Binary' = do
  fromEnv <- lookupEnv "L4_BIN"
  case fromEnv of
    Just p -> do
      ok <- doesFileExist p
      if ok then pure p else failWith ("L4_BIN set but not a file: " ++ p)
    Nothing -> do
      tryCabal <- cabalListBin
      case tryCabal of
        Just p -> pure p
        Nothing -> failWith
          "Could not find the l4 binary. Set L4_BIN or run via 'cabal test'."
  where
    failWith msg = do
      putStrLn ("ERROR: " ++ msg)
      exitFailure

    -- Best-effort: try `cabal list-bin exe:l4` from cwd.
    cabalListBin :: IO (Maybe FilePath)
    cabalListBin = do
      (code, out, _err) <- readCreateProcessWithExitCode
        (proc "cabal" ["list-bin", "exe:l4"]) ""
      case code of
        ExitSuccess ->
          let path = trim out
          in do
            ok <- doesFileExist path
            pure (if ok then Just path else Nothing)
        _ -> pure Nothing

    trim = reverse . dropWhile isSpace . reverse . dropWhile isSpace
    isSpace c = c == ' ' || c == '\n' || c == '\r' || c == '\t'

----------------------------------------------------------------------------
-- Helpers for running the CLI
----------------------------------------------------------------------------

-- | Run l4 with @XDG_DATA_HOME@ pointed at a caller-controlled directory and
-- @JL4_LIBRARY_PATH@ dropped (so 'resolveLibrary' reports
-- @hasExplicitPath = False@ and the resolver consults the embedded stdlib and
-- the ambient tiers). This is the dev regime the library-shadow
-- tests exercise — CI normally exports @JL4_LIBRARY_PATH@, which hides it.
-- | Try to create a symbolic link; 'Left' says why it could not be made. On
-- Windows an account without the symlink privilege gets "permission denied".
-- Any other failure is a real one and is rethrown.
tryLink :: FilePath -> FilePath -> IO (Either String ())
tryLink target link = do
  r <- try (createFileLink target link) :: IO (Either IOException ())
  case r of
    Right () -> pure (Right ())
    Left e
      | isPermissionError e -> pure (Left ("cannot create a symbolic link here (" <> show e <> ")"))
      | otherwise -> throwIO e

-- | Create a symbolic link, or mark the example pending where this account may
-- not: the example is about what @l4@ does with a link, not about whether the
-- platform lets a test make one.
linkOrPending :: FilePath -> FilePath -> IO ()
linkOrPending target link = tryLink target link >>= either pendingWith pure

runL4WithXdgHome :: FilePath -> FilePath -> [String] -> IO Output
runL4WithXdgHome = runL4WithXdgHomeIn Nothing

runL4WithXdgHomeIn :: Maybe FilePath -> FilePath -> FilePath -> [String] -> IO Output
runL4WithXdgHomeIn mCwd xdgHome bin args = do
  parentEnv <- getEnvironment
  let childEnv =
        ("XDG_DATA_HOME", xdgHome)
          : filter (\(k, _) -> k /= "JL4_LIBRARY_PATH" && k /= "XDG_DATA_HOME")
                   parentEnv
  runL4In mCwd (Just childEnv) bin args

-- | Run l4 with library resolution forced onto the embedded-library fallback:
-- no @JL4_LIBRARY_PATH@, and an /empty/ XDG store (so no user-level
-- @~/.local/share/jl4/libraries@ on the runner interferes). This is the exact
-- regime smucclaw/l4-ide#906 is about.
runL4EmbeddedOnly :: FilePath -> [String] -> IO Output
runL4EmbeddedOnly = runL4EmbeddedOnlyIn Nothing

-- | 'runL4EmbeddedOnly' from a caller-chosen working directory. Used to run the
-- CLI the way a user does — @l4 check main.l4@ from inside the project — which
-- makes the resolver's root directory @"."@.
runL4EmbeddedOnlyIn :: Maybe FilePath -> FilePath -> [String] -> IO Output
runL4EmbeddedOnlyIn mCwd bin args = do
  tmp <- getTemporaryDirectory
  let emptyXdg = tmp </> "l4-embedded-only-xdg"
  createDirectoryIfMissing True emptyXdg
  runL4WithXdgHomeIn mCwd emptyXdg bin args

-- | Assert the CLI exited 0 with a given substring on stdout.
expectOk :: FilePath -> [String] -> String -> IO ()
expectOk bin args expectedSubstring = do
  Output code sout serr <- runL4 bin args
  case code of
    ExitSuccess ->
      unless (expectedSubstring `isInfixOf` sout) $
        expectationFailure $
          "Expected stdout to contain " ++ show expectedSubstring
          ++ "\n--- stdout ---\n" ++ sout
          ++ "\n--- stderr ---\n" ++ serr
    ExitFailure n -> expectationFailure $
      "Expected success but exited " ++ show n
      ++ "\n--- stdout ---\n" ++ sout
      ++ "\n--- stderr ---\n" ++ serr

-- | Assert the CLI exited non-zero.
expectFail :: FilePath -> [String] -> IO ()
expectFail bin args = do
  Output code _ _ <- runL4 bin args
  case code of
    ExitFailure _ -> pure ()
    ExitSuccess   -> expectationFailure "Expected non-zero exit; got success"

-- | Assert the CLI exited with status 1, which is what a failed check or run
-- gives on every platform.
expectExit1 :: FilePath -> [String] -> IO ()
expectExit1 bin args = do
  Output code _ _ <- runL4 bin args
  code `shouldBe` ExitFailure 1

-- | Assert a command run with @--json@ reports @ok: false@ and says why: the
-- envelope must carry at least one diagnostic.
expectJsonNotOk :: FilePath -> [String] -> IO ()
expectJsonNotOk bin args = do
  env <- jsonEnvelope bin (args ++ ["--json"])
  objField env "ok" `shouldBe` Just (Bool False)
  case objField env "diagnostics" of
    Just (Array ds) -> length ds `shouldSatisfy` (> 0)
    other -> expectationFailure ("Expected a diagnostics array, got " ++ show other)

-- | Whether some line of the text ends with the needle. Written against text
-- whose carriage returns are already gone, so a needle never has to span a line
-- break (and so never has to name one).
endsLine :: String -> String -> Bool
endsLine needle = any (needle `isSuffixOf`) . lines

-- | The lines joined by line feeds, for a needle that spans several of them.
joinLines :: [String] -> String
joinLines = intercalate "\n"

-- | Assert @l4 nlg SOURCE@ exits 0 and prints exactly the committed golden,
-- line endings aside: on Windows the output, or a golden checked out there, can
-- end its lines with a carriage return.
expectNlgGolden :: FilePath -> FilePath -> FilePath -> IO ()
expectNlgGolden bin source golden = do
  Output code sout serr <- runL4 bin ["nlg", source]
  expected <- T.unpack . TE.decodeUtf8Lenient <$> BS.readFile golden
  code `shouldBe` ExitSuccess
  unless (filter (/= '\r') sout == filter (/= '\r') expected) $
    expectationFailure $
      "l4 nlg " ++ source ++ " differs from " ++ golden
      ++ "\n--- stdout ---\n" ++ sout
      ++ "\n--- stderr ---\n" ++ serr

-- | Parse the stdout of a --json run as a JSON envelope.
jsonEnvelope :: FilePath -> [String] -> IO Value
jsonEnvelope bin args = do
  Output _ sout _ <- runL4 bin args
  case eitherDecode (BSL8.pack sout) of
    Right v  -> pure v
    Left err -> do
      expectationFailure ("JSON parse failed: " ++ err ++ "\nstdout:\n" ++ sout)
      error "unreachable"

objField :: Value -> String -> Maybe Value
objField (Object km) k = KeyMap.lookup (Key.fromString k) km
objField _ _ = Nothing

-- | The text of the @Evaluation[n]@ block in the output of @l4 run@: from its
-- header up to the next block's header, or to the end. Empty when there is no
-- such block. Written against text whose carriage returns are already gone.
evalBlock :: Int -> String -> T.Text
evalBlock n out =
  let marker = T.pack ("Evaluation[" <> show n <> "]")
      (_, fromHere) = T.breakOn marker (T.pack out)
  in fst (T.breakOn "Evaluation[" (T.drop (T.length marker) fromHere))

-- | The diagnostic that @l4 run@ printed on standard error against a range
-- starting at column 1 of the given line: from its @Range:@ row to the next
-- @File:@ row. Empty when none starts there.
diagnosticAtLine :: Int -> String -> T.Text
diagnosticAtLine line err =
  fst $ T.breakOn "File:" $ T.drop 1 $
    snd $ T.breakOn (T.pack ("Range:    " <> show line <> ":1-")) (T.pack err)

-- | @l4 run FILE@ on a three-directive file whose middle directive, on the given
-- line, cannot be evaluated: the run fails, and the other two directives still
-- print their results (2 and 4). The middle one's message is in its own
-- @Evaluation[2]@ block and is also printed on standard error against its line,
-- as an error.
expectMiddleLostInText :: FilePath -> FilePath -> Int -> [String] -> IO ()
expectMiddleLostInText bin fixture midLine messages = do
  Output code sout0 serr0 <- runL4 bin ["run", fixture]
  let sout = filter (/= '\r') sout0
      serr = filter (/= '\r') serr0
  code `shouldBe` ExitFailure 1
  evalBlock 1 sout `shouldSatisfy` T.isInfixOf "Result:\n  2\n"
  evalBlock 3 sout `shouldSatisfy` T.isInfixOf "Result:\n  4\n"
  forM_ messages \m -> do
    evalBlock 2 sout `shouldSatisfy` T.isInfixOf (T.pack m)
    diagnosticAtLine midLine serr `shouldSatisfy` T.isInfixOf "DiagnosticSeverity_Error"
    diagnosticAtLine midLine serr `shouldSatisfy` T.isInfixOf (T.pack m)

-- | The same file with @--json@: @ok@ is false, there are three results, and the
-- two outer ones are 2 and 4. The middle one carries the message, as its @value@
-- or, for an @#ASSERT@, its @error@.
expectMiddleLostInJson :: FilePath -> FilePath -> [String] -> IO ()
expectMiddleLostInJson bin fixture messages = do
  expectExit1 bin ["run", "--json", fixture]
  env <- jsonEnvelope bin ["run", "--json", fixture]
  objField env "ok" `shouldBe` Just (Bool False)
  case [ r | Array rs <- maybe [] pure (objField env "results"), r <- toList rs ] of
    [first, middle, final] -> do
      objField first "value" `shouldBe` Just (String "2")
      objField final "value" `shouldBe` Just (String "4")
      let said = T.concat [ s | k <- ["value", "error"], Just (String s) <- [objField middle k] ]
      forM_ messages \m -> said `shouldSatisfy` T.isInfixOf (T.pack m)
    other -> expectationFailure ("Expected three results, got " ++ show (length other))

----------------------------------------------------------------------------
-- Fixtures
----------------------------------------------------------------------------

-- | Rules for the query planners, one of which reads a helper it imports.
queryPlanDeclineDir :: FilePath
queryPlanDeclineDir = fixtureDir </> "refuse-queryplan"

-- The eleven-plus-two placement rows for an @nlg on a rule's head. Its
-- `.nlg.golden` pins the `l4 nlg` columns; `l4 render` has no golden anywhere in
-- the tree, so the tests below are the only thing pinning that the two
-- projections agree (smucclaw/l4-ide#972).
nlgHeadPlacementSource :: FilePath
nlgHeadPlacementSource = "examples/ok/nlg-head-placement.l4"

-- Rules whose meaning a flat rendering would change, one per case.
renderMeaningFixture :: FilePath
renderMeaningFixture = fixtureDir </> "render-meaning.l4"

-- Rules whose rendering needs the renderer's own connecting words.
renderHebrewWordsFixture :: FilePath
renderHebrewWordsFixture = fixtureDir </> "render-hebrew-words.l4"

-- A module that checks, importing one that does not.
renderBrokenImportFixture, renderBrokenImportLib :: FilePath
renderBrokenImportFixture = fixtureDir </> "render-broken-import.l4"
renderBrokenImportLib     = fixtureDir </> "render-broken-import-lib.l4"

-- The shape of a document, as `l4 render` lays it out.
renderHouseStyleFixture :: FilePath
renderHouseStyleFixture = fixtureDir </> "render-house-style.l4"

-- An @nlg on its own line above a rule that has no GIVEN.
nlgOwnLineFixture :: FilePath
nlgOwnLineFixture = fixtureDir </> "nlg-own-line.l4"

-- An @nlg on a MIXFIX definition, read at a call site in the same module, and
-- across an IMPORT. The importing fixture makes the same calls, row for row,
-- as the local one (less one row it says it leaves out), so one expected list
-- serves both.
nlgMixfixLocalFixture, nlgMixfixImportFixture, nlgMixfixImportLib :: FilePath
nlgMixfixLocalFixture  = fixtureDir </> "nlg-mixfix-local.l4"
nlgMixfixImportFixture = fixtureDir </> "nlg-mixfix-import.l4"
nlgMixfixImportLib     = fixtureDir </> "nlg-mixfix-import-lib.l4"

-- A rule imported through two levels: top imports mid, which imports deep.
-- `mid rule` makes a WITH call to a function in deep and is shown in top's
-- document under "Imported definitions".
nlgTransTop, nlgTransMid, nlgTransDeep :: FilePath
nlgTransTop  = fixtureDir </> "nlg-trans-top.l4"
nlgTransMid  = fixtureDir </> "nlg-trans-mid.l4"
nlgTransDeep = fixtureDir </> "nlg-trans-deep.l4"

-- A herald belongs to the definition a call resolved to. The main module reuses
-- the names of definitions that carry heralds, in the library next to it and in
-- the prelude, for definitions of its own.
-- A rule named but not called: passed on as a value, or named with no inputs.
nlgBareReference :: FilePath
nlgBareReference = fixtureDir </> "nlg-bare-reference.l4"

-- Nested arithmetic, each #EVAL commented with its value.
nlgArithGrouping :: FilePath
nlgArithGrouping = fixtureDir </> "nlg-arith-grouping.l4"

-- Arithmetic whose operand is a call, a rule's sentence or an IF.
nlgArithOperands, renderArithOperands :: FilePath
nlgArithOperands    = fixtureDir </> "nlg-arith-operands.l4"
renderArithOperands = fixtureDir </> "render-arith-operands.l4"

-- A NOT beside AND or OR, in each shape that denies with more than one word.
renderNotScope :: FilePath
renderNotScope = fixtureDir </> "render-not-scope.l4"

-- A condition that fills a slot of a rule's sentence.
slotScope :: FilePath
slotScope = fixtureDir </> "slot-scope.l4"

-- A slot that another slot comes after, and a sentence that fills a slot.
slotScopeSentence :: FilePath
slotScopeSentence = fixtureDir </> "slot-scope-sentence.l4"

-- Library sentences at a call site, and library aliases used at two types.
nlgLibraryWording, libraryAliasTwoTypes, renderDeepNesting :: FilePath
nlgLibraryWording    = fixtureDir </> "nlg-library-wording.l4"
libraryAliasTwoTypes = fixtureDir </> "library-alias-two-types.l4"
renderDeepNesting = fixtureDir </> "render-deep-nesting.l4"

-- Which rule a HENCE or LEST belongs to (smucclaw/l4-ide#1068).
lestLayoutRepro, lestLayoutFixture, lestLayoutHanging, lestLayoutHenceAfterLest :: FilePath
lestLayoutRepro = fixtureDir </> "lest-layout-1068.l4"
lestLayoutFixture = fixtureDir </> "lest-layout.l4"
lestLayoutHanging = fixtureDir </> "lest-layout-hanging.l4"
lestLayoutHenceAfterLest = fixtureDir </> "lest-layout-hence-after-lest.l4"

clauseLayoutOutside :: FilePath
clauseLayoutOutside = fixtureDir </> "clause-layout-1074-outside.l4"

clauseLayoutHeadline, clauseLayoutSecondLest :: FilePath
clauseLayoutHeadline = fixtureDir </> "clause-layout-1074-headline.l4"
clauseLayoutSecondLest = fixtureDir </> "clause-layout-1074-second-lest.l4"

nlgOwnerMain, nlgOwnerLib, nlgOwnerOverload :: FilePath
nlgOwnerMain     = fixtureDir </> "nlg-owner-main.l4"
nlgOwnerLib      = fixtureDir </> "nlg-owner-lib.l4"
nlgOwnerOverload = fixtureDir </> "nlg-owner-overload.l4"

-- A positional call is a record construction only if its head is the record's
-- constructor. The main module has records named like a function in the library
-- (no herald) and like a function in the prelude (with one).
nlgPositionalMain, nlgPositionalLib :: FilePath
nlgPositionalMain = fixtureDir </> "nlg-positional-main.l4"
nlgPositionalLib  = fixtureDir </> "nlg-positional-lib.l4"

-- The example the syntax reference links for this: one mixfix function with a
-- herald, and a rule that calls it. The test that reads it pins the page's
-- claim, not just the output.
-- Mixfix calls with no @nlg, which read as they were written.
nlgMixfixCallFixture :: FilePath
nlgMixfixCallFixture = fixtureDir </> "nlg-mixfix-call.l4"

nlgMixfixDocExample :: FilePath
nlgMixfixDocExample = "../doc/reference/syntax/nlg-mixfix-example.l4"

-- The `l4 nlg` differential pairs: a corpus module and the golden jl4-test
-- wrote for it.
nlgPromissorySource, nlgPromissoryGolden, nlgShowcaseSource, nlgShowcaseGolden :: FilePath
nlgPromissorySource = "examples/legal/promissory-note.l4"
nlgPromissoryGolden = "examples/legal/tests/promissory-note.nlg.golden"
nlgShowcaseSource   = "examples/legal/directive-showcase.l4"
nlgShowcaseGolden   = "examples/legal/tests/directive-showcase.nlg.golden"

bilingualFixture :: FilePath
bilingualFixture = fixtureDir </> "bilingual.l4"

bilingualFramesFixture :: FilePath
bilingualFramesFixture = fixtureDir </> "bilingual-frames.l4"

bilingualFramesRegionFixture :: FilePath
bilingualFramesRegionFixture = fixtureDir </> "bilingual-frames-region.l4"

-- | Typechecks cleanly; one @#ASSERT@ holds and one evaluates to FALSE.
assertFailsFixture :: FilePath
assertFailsFixture = fixtureDir </> "assert-fails.l4"

-- | One @#EVAL@ and one @#EVALTRACE@ over the same call: the "Trace:" section
-- of @l4 run@ must show a trace under the second and say none was captured
-- under the first.
runEvalTraceFixture :: FilePath
runEvalTraceFixture = fixtureDir </> "run-evaltrace.l4"

-- | Imports 'runEvalTraceFixture' and has an @#EVALTRACE@ of its own: @l4 run@
-- shows and keeps the trace of the second only.
runEvalTraceImporterFixture :: FilePath
runEvalTraceImporterFixture = fixtureDir </> "run-evaltrace-importer.l4"

veryLargeFixture :: FilePath
veryLargeFixture = fixtureDir </> "very-large-rules.l4"

cleanFixture, evalFixture, errorFixture, garbageFixture :: FilePath
cleanFixture   = fixtureDir </> "clean.l4"
evalFixture    = fixtureDir </> "eval.l4"
errorFixture   = fixtureDir </> "typecheck-error.l4"
garbageFixture = fixtureDir </> "garbage.l4"

-- | A module that declares @\@lang en@, which a module that declares nothing
-- already is; and one that declares @en@ and then @he@, so is not redundant.
langEnHintFixture, langEnThenHeFixture :: FilePath
langEnHintFixture   = fixtureDir </> "lang-en-hint.l4"
langEnThenHeFixture = fixtureDir </> "lang-en-then-he.l4"

-- | A French module whose one wording is tagged @FR@, which differs from the
-- declared @fr@ only in case.
langTagCaseFixture :: FilePath
langTagCaseFixture = fixtureDir </> "lang-tag-case.l4"

traceOverflowFixture, traceLoopFixture :: FilePath
traceOverflowFixture = fixtureDir </> "trace-overflow.l4"
traceLoopFixture     = fixtureDir </> "trace-loop.l4"

evalTraceFixture, evalTraceLineBreakFixture :: FilePath
evalTraceFixture = fixtureDir </> "evaltrace.l4"
evalTraceLineBreakFixture = fixtureDir </> "evaltrace-line-break.l4"

batchRuleOperandsFixture :: FilePath
batchRuleOperandsFixture = fixtureDir </> "batch-rule-operands.l4"

batchActionArgsFixture, batchActionArgsInputs :: FilePath
batchActionArgsFixture = fixtureDir </> "batch-action-args.l4"
batchActionArgsInputs  = fixtureDir </> "batch-action-args.json"

-- | A file that calls mixfix rules, one of them in a file it imports.
batchMixfixFixture, batchMixfixRulesFixture, batchMixfixInputs :: FilePath
batchMixfixFixture      = fixtureDir </> "batch-mixfix.l4"
batchMixfixRulesFixture = fixtureDir </> "batch-mixfix-rules.l4"
batchMixfixInputs       = fixtureDir </> "batch-mixfix.json"

breachInputsFixture :: FilePath
breachInputsFixture = fixtureDir </> "breach-inputs.json"

batchEligFixture, batchDataJson, batchDataCsv, batchMixedJson :: FilePath
batchEligFixture = fixtureDir </> "batch-elig.l4"
batchDataJson    = fixtureDir </> "batch-data.json"
batchDataCsv     = fixtureDir </> "batch-data.csv"
batchMixedJson   = fixtureDir </> "batch-mixed.json"

batchCodeFixture, batchExponentCsv, batchMaybeFixture, batchMaybeBadJson, batchMaybeTextJson :: FilePath
batchCodeFixture  = fixtureDir </> "batch-code.l4"
batchExponentCsv  = fixtureDir </> "batch-exponent.csv"
batchMaybeFixture = fixtureDir </> "batch-maybe.l4"
batchMaybeBadJson = fixtureDir </> "batch-maybe-bad.json"
batchMaybeTextJson = fixtureDir </> "batch-maybe-text.json"

-- | A type whose only constructor is named like it, as an input.
batchRecordLikeFixture, batchRecordLikeJson :: FilePath
batchRecordLikeFixture = fixtureDir </> "batch-record-like.l4"
batchRecordLikeJson = fixtureDir </> "batch-record-like.json"

-- | A type whose only constructor is named like it and carries no fields.
batchUnitFixture, batchUnitJson :: FilePath
batchUnitFixture = fixtureDir </> "batch-unit.l4"
batchUnitJson = fixtureDir </> "batch-unit.json"

-- | Types that take a type, as inputs.
batchTypeParamsFixture, batchTypeParamsJson :: FilePath
batchTypeParamsFixture = fixtureDir </> "batch-type-params.l4"
batchTypeParamsJson = fixtureDir </> "batch-type-params.json"

batchEnumerationFixture, batchEnumerationJson :: FilePath
batchEnumerationFixture = fixtureDir </> "batch-enumeration.l4"
batchEnumerationJson = fixtureDir </> "batch-enumeration.json"

-- | A constructor that carries data, as a result, and that result sent back.
batchTaggedResultFixture, batchTaggedResultJson, batchTaggedResultBackJson :: FilePath
batchTaggedResultFixture = fixtureDir </> "batch-tagged-result.l4"
batchTaggedResultJson = fixtureDir </> "batch-tagged-result.json"
batchTaggedResultBackJson = fixtureDir </> "batch-tagged-result-back.json"

-- | A constructor that carries data, as an input.
batchTaggedFixture, batchTaggedJson :: FilePath
batchTaggedFixture = fixtureDir </> "batch-tagged.l4"
batchTaggedJson = fixtureDir </> "batch-tagged.json"

-- | An EITHER input, as the input itself and as a record's field.
batchFactsFixture, batchFactsJson, batchFactsMembersJson, batchFactsShareJson :: FilePath
batchFactsFixture = fixtureDir </> "batch-facts.l4"
batchFactsJson = fixtureDir </> "batch-facts.json"
batchFactsMembersJson = fixtureDir </> "batch-facts-members.json"
batchFactsShareJson = fixtureDir </> "batch-facts-share.json"

batchEitherFixture, batchEitherJson, batchEitherBoxedJson :: FilePath
batchEitherFixture = fixtureDir </> "batch-either.l4"
batchEitherJson = fixtureDir </> "batch-either.json"
batchEitherBoxedJson = fixtureDir </> "batch-either-boxed.json"

-- | A CSV with columns no input declares, run against 'batchEligFixture'.
batchUndeclaredColumnCsv :: FilePath
batchUndeclaredColumnCsv = fixtureDir </> "batch-undeclared-column.csv"

-- | Blank CSV cells (T3c): one STRING input that has to be given and one MAYBE
-- STRING input that need not be, and an income column left blank.
batchBlankFixture, batchBlankCsv, batchBlankIncomeCsv, batchSingleObjectJson :: FilePath
batchBlankFixture   = fixtureDir </> "batch-blank.l4"
batchBlankCsv       = fixtureDir </> "batch-blank.csv"
batchBlankIncomeCsv = fixtureDir </> "batch-blank-income.csv"

-- | A cases file that holds one object, not an array.
batchSingleObjectJson = fixtureDir </> "batch-single-object.json"

-- | CSV cells for inputs that are neither a NUMBER nor a BOOLEAN: a choice
-- (@DECLARE Answer IS ONE OF True, False, Unknown@), a @MAYBE@ choice, a DATE,
-- and synonyms of a NUMBER and a BOOLEAN, which are still read as those.
batchDeclaredText, batchDeclaredTextAnswers, batchDeclaredTextOptional, batchDeclaredTextDates, batchDeclaredTextSynonyms :: FilePath
batchDeclaredText         = fixtureDir </> "batch-declared-text.l4"
batchDeclaredTextAnswers  = fixtureDir </> "batch-declared-text-answers.csv"
batchDeclaredTextOptional = fixtureDir </> "batch-declared-text-optional.csv"
batchDeclaredTextDates    = fixtureDir </> "batch-declared-text-dates.csv"
batchDeclaredTextSynonyms = fixtureDir </> "batch-declared-text-synonyms.csv"

-- | Inputs declared through a type synonym (@DECLARE Year IS A NUMBER@, a
-- BOOLEAN, a MAYBE), with the plain types beside them as the control, and the
-- cases for each.
batchSynonym, batchSynonymYearJson, batchSynonymFlagJson, batchSynonymYearCsv, batchSynonymFlagCsv :: FilePath
batchSynonym         = fixtureDir </> "batch-synonym.l4"
batchSynonymYearJson = fixtureDir </> "batch-synonym-year.json"
batchSynonymFlagJson = fixtureDir </> "batch-synonym-flag.json"
batchSynonymYearCsv  = fixtureDir </> "batch-synonym-year.csv"
batchSynonymFlagCsv  = fixtureDir </> "batch-synonym-flag.csv"

-- | CSV files that cannot be read: a stray quote, an empty file, and a quote
-- that opens a cell and is never closed (at the end of the file, in the middle
-- of it, with Windows line ends, as half of a doubled quote, in the header),
-- with the control of a cell that closes at the very end of the file.
batchCsvBadQuote, batchCsvEmpty, batchCsvOpenQuoteEof, batchCsvOpenQuoteMid, batchCsvOpenQuoteCrlf
  , batchCsvOpenQuoteDoubled, batchCsvOpenQuoteHeader, batchCsvQuoteClosesAtEof :: FilePath
batchCsvBadQuote     = fixtureDir </> "batch-csv-bad-quote.csv"
batchCsvEmpty        = fixtureDir </> "batch-csv-empty.csv"
batchCsvOpenQuoteEof     = fixtureDir </> "batch-csv-open-quote-eof.csv"
batchCsvOpenQuoteMid     = fixtureDir </> "batch-csv-open-quote-mid.csv"
batchCsvOpenQuoteCrlf    = fixtureDir </> "batch-csv-open-quote-crlf.csv"
batchCsvOpenQuoteDoubled = fixtureDir </> "batch-csv-open-quote-doubled.csv"
batchCsvOpenQuoteHeader  = fixtureDir </> "batch-csv-open-quote-header.csv"
batchCsvQuoteClosesAtEof = fixtureDir </> "batch-csv-quote-closes-at-eof.csv"

-- | CSV files whose shape the reader has to get right: a file with one column
-- (where a row of one empty cell and a blank line look alike), a UTF-8
-- byte-order mark before the header, records with too few or too many cells,
-- and CRLF line ends with a quoted cell that holds a line break.
batchOneColFixture, batchOneColCsv, batchOneColSpacesCsv, batchBomCsv, batchRaggedCsv, batchCrlfCsv :: FilePath
batchOneColFixture   = fixtureDir </> "batch-onecol.l4"
batchOneColCsv       = fixtureDir </> "batch-onecol.csv"
batchOneColSpacesCsv = fixtureDir </> "batch-onecol-spaces.csv"
batchBomCsv          = fixtureDir </> "batch-bom.csv"
batchRaggedCsv       = fixtureDir </> "batch-ragged.csv"
batchCrlfCsv         = fixtureDir </> "batch-crlf.csv"

-- | A string literal holding a line break and a tab (smucclaw/l4-ide#1028).
batchLineBreakFixture, batchLineBreakJson :: FilePath
batchLineBreakFixture = fixtureDir </> "batch-string-line-break.l4"
batchLineBreakJson    = fixtureDir </> "batch-string-line-break.json"

-- | Cases that send text for a NUMBER or BOOLEAN input (@"25"@, @"false"@) or a
-- CSV cell for a STRING input, run against 'batchEligFixture' and
-- 'batchCodeFixture'.
batchDeclaredStringsJson, batchDeclaredStringsYaml, batchDeclaredStringCellsCsv, batchDeclaredBadNumberJson, batchDeclaredNumberForStringJson :: FilePath
batchDeclaredStringsJson           = fixtureDir </> "batch-declared-strings.json"
batchDeclaredStringsYaml           = fixtureDir </> "batch-declared-strings.yaml"
batchDeclaredStringCellsCsv        = fixtureDir </> "batch-declared-string-cells.csv"
batchDeclaredBadNumberJson         = fixtureDir </> "batch-declared-bad-number.json"
batchDeclaredNumberForStringJson   = fixtureDir </> "batch-declared-number-for-string.json"

-- | Decode stdout as a single JSON array (for @l4 batch --format json@).
decodeArray :: String -> IO [Value]
decodeArray sout =
  case eitherDecode (BSL8.pack sout) of
    Right (Array v)  -> pure (foldr (:) [] v)
    Right other      -> do
      expectationFailure ("Expected a JSON array, got: " ++ show other)
      error "unreachable"
    Left err         -> do
      expectationFailure ("JSON array parse failed: " ++ err ++ "\nstdout:\n" ++ sout)
      error "unreachable"

-- | Count non-blank lines (each NDJSON row is one line).
nonBlankLines :: String -> Int
nonBlankLines = length . filter (not . all (`elem` (" \t\r" :: String))) . lines

batchEscapeFixture, batchEscapeInput, batchEscapeRoundtripJson, batchEscapeCellsCsv :: FilePath
batchEscapeFixture = fixtureDir </> "batch-escape.l4"
batchEscapeInput   = fixtureDir </> "batch-escape-input.json"
batchEscapeRoundtripJson = fixtureDir </> "batch-escape-roundtrip.json"
batchEscapeCellsCsv = fixtureDir </> "batch-escape-cells.csv"

-- Diamond over the embedded-library fallback (smucclaw/l4-ide#906): main imports two
-- embedded siblings that share the embedded 'daydate' bottom.
embeddedDiamondEntry :: FilePath
embeddedDiamondEntry = fixtureDir </> "embedded-diamond" </> "main.l4"

-- Library-shadow fixtures (specs/as-built/import-resolution.md): a bare `IMPORT prelude` with no
-- project-scoped copy (embedded must win over a poisoned XDG store), and a
-- companion with a project-local prelude override (which must win over the
-- embedded stdlib).
shadowEmbeddedEntry, shadowSiblingEntry, shadowExtraEntry :: FilePath
shadowEmbeddedEntry = fixtureDir </> "library-shadow" </> "embedded-wins" </> "main.l4"
shadowSiblingEntry  = fixtureDir </> "library-shadow" </> "sibling-wins"  </> "main.l4"
shadowExtraEntry    = fixtureDir </> "library-shadow" </> "xdg-extra"     </> "main.l4"

-- Directories of the shadow fixtures, for the tests that run the CLI from
-- INSIDE the project (@l4 check main.l4@) rather than naming the fixture by a
-- path with a directory component.
shadowEmbeddedDir, shadowSiblingDir, shadowImporterDir :: FilePath
shadowEmbeddedDir = fixtureDir </> "library-shadow" </> "embedded-wins"
shadowSiblingDir  = fixtureDir </> "library-shadow" </> "sibling-wins"
shadowImporterDir = fixtureDir </> "library-shadow" </> "embedded-importer"

-- A project-local override of a module that an EMBEDDED library imports.
shadowImporterEntry :: FilePath
shadowImporterEntry = shadowImporterDir </> "main.l4"

-- | A @\@ref@ that trails its code (line 4) and one with nothing after it
-- (line 8): two warnings, no error.
refTrailingFixture :: FilePath
refTrailingFixture = fixtureDir </> "ref-trailing.l4"

-- | Multi-clause groups whose compiled form, printed back as source for
-- @l4 batch@, met a drafter's name or depended on the source text around it
-- (review of legalese/l4-ide#545 and #581); see the fixtures.
batchClauses, batchClausesCapture, batchClausesCatchAll, batchClausesDitto, batchClausesDittoHead
  , batchClausesTabs, batchClausesString
  , batchClausesColours, batchClausesBooleans, batchClausesB :: FilePath
batchClauses          = fixtureDir </> "batch-multi-clause.l4"
batchClausesCapture   = fixtureDir </> "batch-multi-clause-capture.l4"
batchClausesCatchAll  = fixtureDir </> "batch-multi-clause-catch-all.l4"
batchClausesDitto     = fixtureDir </> "batch-multi-clause-ditto.l4"
batchClausesDittoHead = fixtureDir </> "batch-multi-clause-ditto-head.l4"
batchClausesTabs      = fixtureDir </> "batch-multi-clause-tabs.l4"
batchClausesString    = fixtureDir </> "batch-multi-clause-string.l4"
batchClausesColours   = fixtureDir </> "batch-multi-clause-colours.json"
batchClausesBooleans  = fixtureDir </> "batch-multi-clause-booleans.json"
batchClausesB         = fixtureDir </> "batch-multi-clause-b.json"

-- | Two multi-clause groups, for how @l4 render@ and a trace name their parts.
multiClauseRenderFixture :: FilePath
multiClauseRenderFixture = fixtureDir </> "multi-clause-render.l4"

-- Import-cycle fixtures: entry points of small multi-file rings, and one whose
-- entry file imports a ring without being part of it.
cycle3Entry, cycle3OutsideEntry, cycle2Entry, selfImportEntry :: FilePath
cycle3Entry        = fixtureDir </> "cycle3"     </> "cyca.l4"
cycle3OutsideEntry = fixtureDir </> "cycle3"     </> "outside.l4"
cycle2Entry        = fixtureDir </> "cycle2"     </> "dua.l4"
selfImportEntry    = fixtureDir </> "selfimport" </> "solo.l4"

-- Multi-file imports that are not rings: a clean one, one whose imported module
-- only warns, and four that cannot be loaded cleanly: an imported module with a
-- type error, with a syntax error, and with a string that is never closed, and an
-- IMPORT of a module that does not exist. In each of those the entry file is
-- itself fine, and never uses anything from the import. The first two are guards
-- against the import check over-firing.
cleanImportEntry, warningImportEntry, brokenImportEntry :: FilePath
cleanImportEntry   = fixtureDir </> "imports-ok"      </> "main.l4"
warningImportEntry = fixtureDir </> "imports-warning" </> "main.l4"
brokenImportEntry  = fixtureDir </> "imports-error"   </> "main.l4"

syntaxImportEntry, lexImportEntry, missingImportEntry :: FilePath
syntaxImportEntry  = fixtureDir </> "imports-syntax"  </> "main.l4"
lexImportEntry     = fixtureDir </> "imports-lex"     </> "main.l4"
missingImportEntry = fixtureDir </> "imports-missing" </> "main.l4"

----------------------------------------------------------------------------
-- Tests
----------------------------------------------------------------------------

main :: IO ()
main = do
  bin <- locateL4Binary
  putStrLn ("Using l4 binary: " ++ bin)
  -- Sanity check fixtures exist (test suite must be run from repo root).
  for_ ([ cleanFixture, evalFixture, errorFixture, garbageFixture
       , breachInputsFixture, batchRuleOperandsFixture
       , batchActionArgsFixture, batchActionArgsInputs
       , batchMixfixFixture, batchMixfixRulesFixture, batchMixfixInputs
       , batchEscapeFixture, batchEscapeInput, batchEscapeRoundtripJson, batchEscapeCellsCsv
       , evalTraceFixture, traceOverflowFixture, traceLoopFixture, refTrailingFixture
       , langEnHintFixture, langEnThenHeFixture, langTagCaseFixture
       , bilingualFixture, bilingualFramesFixture
       , batchClauses, batchClausesCapture, batchClausesCatchAll, batchClausesDitto
       , batchClausesDittoHead, batchClausesTabs, batchClausesString
       , batchClausesColours, batchClausesBooleans, batchClausesB
       , multiClauseRenderFixture
       , cycle3Entry, cycle3OutsideEntry, cycle2Entry, selfImportEntry
       , cleanImportEntry, warningImportEntry, brokenImportEntry
       , syntaxImportEntry, lexImportEntry, missingImportEntry
       , nlgPromissorySource, nlgPromissoryGolden, nlgShowcaseSource, nlgShowcaseGolden
       , nlgHeadPlacementSource
       , renderMeaningFixture, renderHouseStyleFixture, nlgOwnLineFixture
       , renderBrokenImportFixture, renderBrokenImportLib, renderHebrewWordsFixture
       , nlgMixfixLocalFixture, nlgMixfixImportFixture, nlgMixfixImportLib, nlgMixfixDocExample
       , nlgMixfixCallFixture, nlgTransTop, nlgTransMid, nlgTransDeep
       , nlgOwnerMain, nlgOwnerLib, nlgOwnerOverload, nlgBareReference
       , nlgArithGrouping, nlgArithOperands, renderArithOperands, renderNotScope
       , slotScope, slotScopeSentence, nlgLibraryWording, libraryAliasTwoTypes, renderDeepNesting
       , lestLayoutRepro, lestLayoutFixture, lestLayoutHanging, lestLayoutHenceAfterLest
       , clauseLayoutHeadline, clauseLayoutSecondLest, clauseLayoutOutside
       , nlgPositionalMain, nlgPositionalLib
       , buildIdentityScript, buildIdentityPackageJson ]
       <> Prove.fixtures <> Verify.fixtures <> Coverage.fixtures <> Report.fixtures) \fp -> do
    ok <- doesFileExist fp
    unless ok $ do
      putStrLn ("Missing fixture: " ++ fp)
      putStrLn "Run this suite from the repository root (jl4/ is the working directory)."
      exitFailure
  hspec do
    spec bin
    RunConfigSpec.spec
  where
    for_ xs f = mapM_ f xs

spec :: FilePath -> Spec
spec bin = do
  describe "l4 --help" $ do
    it "lists every subcommand" $ do
      Output code sout _ <- runL4 bin ["--help"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("run" `isInfixOf`)
      sout `shouldSatisfy` ("check" `isInfixOf`)
      sout `shouldSatisfy` ("format" `isInfixOf`)
      sout `shouldSatisfy` ("ast" `isInfixOf`)
      sout `shouldSatisfy` ("batch" `isInfixOf`)
      sout `shouldSatisfy` ("trace" `isInfixOf`)
      sout `shouldSatisfy` ("state-graph" `isInfixOf`)
      -- as a command, on a line of its own: the word alone is in "#EVAL results"
      sout `shouldSatisfy` any ("  lts " `isPrefixOf`) . lines
      sout `shouldSatisfy` ("nlg" `isInfixOf`)

  describe "l4 deploy / redeploy / undeploy / deployments (no network)" $ do
    let expectStderr args mEnv needle = do
          Output code _ serr <- runL4In Nothing mEnv bin args
          code `shouldNotBe` ExitSuccess
          unless (needle `isInfixOf` serr) $
            expectationFailure ("Expected stderr to contain " ++ show needle ++ "\n--- stderr ---\n" ++ serr)
        -- Nothing listens on the discard port; every case below must stop
        -- before connecting.
        noServer = ["--server", "http://127.0.0.1:9"]

    it "are listed in --help, and each takes --help" $ do
      Output _ sout _ <- runL4 bin ["--help"]
      mapM_ (\c -> sout `shouldSatisfy` (c `isInfixOf`)) ["deploy", "redeploy", "undeploy", "deployments", "install"]
      expectOk bin ["deploy", "--help"] "--name"
      expectOk bin ["install", "legalese", "--help"] "--dir"

    it "refuses a deployment name the service would reject" $
      expectStderr (["deploy", cleanFixture, "--name", "bad name!"] ++ noServer) Nothing "may only contain"

    it "refuses to deploy a file that doesn't typecheck" $
      expectStderr (["deploy", errorFixture] ++ noServer) Nothing "doesn't typecheck"

    it "only takes --api-key-file with --server" $
      expectStderr ["deployments", "--api-key-file", cleanFixture] Nothing "--api-key-file only applies with --server"

    it "won't send an API key over plain http to another host" $
      expectStderr ["deployments", "--server", "http://example.com"] (Just [("L4_API_KEY", "k")]) "over plain http"

    it "needs the legalese CLI for Legalese Cloud" $ do
      tmp <- getTemporaryDirectory
      let emptyPath = tmp </> "l4-cli-test-empty-path"
      createDirectoryIfMissing True emptyPath
      expectStderr ["deployments"] (Just [("PATH", emptyPath)]) "l4 install legalese"

    it "won't undeploy without a terminal unless --yes" $
      expectStderr (["undeploy", "anything"] ++ noServer) Nothing "Pass --yes"

  describe "l4 run" $ do
    it "succeeds on a clean file" $
      expectOk bin ["run", cleanFixture] "Checking succeeded."

    -- l4 run prints the export check's warnings, on standard error as its
    -- other diagnostics, and still evaluates the file.
    it "prints the warning for an @export that cannot be deployed, evaluates, and succeeds" $ do
      Output code sout serr <- runL4 bin ["run", fixtureDir </> "run-export-refused.l4"]
      code `shouldBe` ExitSuccess
      serr `shouldSatisfy` ("check/export-function-input" `isInfixOf`)
      serr `shouldSatisfy` ("Source:   export" `isInfixOf`)
      sout `shouldSatisfy` ("Result:\n  12" `isInfixOf`) . filter (/= '\r')
    it "prints the warning for an exported GIVEN with no type, and succeeds" $ do
      Output code sout serr <- runL4 bin ["run", fixtureDir </> "run-export-untyped.l4"]
      code `shouldBe` ExitSuccess
      serr `shouldSatisfy` ("lint/export-untyped-given" `isInfixOf`)
      sout `shouldSatisfy` ("Result:\n  7" `isInfixOf`) . filter (/= '\r')

    -- Each time a file's diagnostics change, the pipeline logs all of them
    -- again, and l4 run and l4 check printed every list: l4 run printed a
    -- type checker's warning three times and an export warning and the
    -- untyped-GIVEN warning twice, l4 check the type checker's warning twice
    -- (review of #779, 2026-11-21). Only the last list of a file is printed.
    it "prints each diagnostic once, on l4 run and l4 check, and in --json" $ do
      let file = fixtureDir </> "run-diagnostics-once.l4"
          occurrences needle hay = length (filter (needle `isPrefixOf`) (tails hay))
          codes = ["Code:     lint/non-exhaustive-match", "Code:     check/export-function-input", "Code:     lint/export-untyped-given"]
      Output runCode runOut runErr <- runL4 bin ["run", file]
      runCode `shouldBe` ExitSuccess
      map (`occurrences` runErr) codes `shouldBe` [1, 1, 1]
      runOut `shouldSatisfy` ("Result:\n  1" `isInfixOf`) . filter (/= '\r')
      Output checkCode _ checkErr <- runL4 bin ["check", file]
      checkCode `shouldBe` ExitSuccess
      map (`occurrences` checkErr) codes `shouldBe` [1, 1, 1]
      Output _ runJson _ <- runL4 bin ["run", "--json", file]
      map (`occurrences` runJson) codes `shouldBe` [1, 1, 1]
    it "still prints a type error once, on l4 run and l4 check" $
      forM_ ["run", "check"] \cmd -> do
        Output code _ serr <- runL4 bin [cmd, errorFixture]
        code `shouldBe` ExitFailure 1
        length (filter ("Code:     check/type-mismatch" `isPrefixOf`) (tails serr)) `shouldBe` 1

    it "emits a well-shaped JSON envelope on a clean file" $ do
      env <- jsonEnvelope bin ["run", cleanFixture, "--json"]
      objField env "ok" `shouldBe` Just (Bool True)
      objField env "diagnostics" `shouldSatisfy` (/= Nothing)
      objField env "results" `shouldSatisfy` (/= Nothing)

    it "prints evaluation results for #EVAL directives" $ do
      Output code sout _ <- runL4 bin ["run", evalFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("Evaluation[1]" `isInfixOf`)
      sout `shouldSatisfy` ("Evaluation[2]" `isInfixOf`)

    it "reports #EVAL results in JSON" $ do
      env <- jsonEnvelope bin ["run", evalFixture, "--json"]
      case objField env "results" of
        Just (Array v) -> length v `shouldBe` 2
        other          -> expectationFailure ("Expected results array, got " ++ show other)

    it "fails on a typecheck error" $
      expectFail bin ["run", errorFixture]

    it "returns ok=false in JSON on a typecheck error" $ do
      env <- jsonEnvelope bin ["run", errorFixture, "--json"]
      objField env "ok" `shouldBe` Just (Bool False)

    it "reports an evaluation error in JSON in the drafter's terms, not as Haskell" $ do
      env <- jsonEnvelope bin ["run", fixtureDir </> "multi-clause-no-match.l4", "--json"]
      case objField env "results" of
        Just (Array v) | [Object r] <- foldr (:) [] v -> case KeyMap.lookup (Key.fromString "value") r of
          Just (String msg) -> do
            T.unpack msg `shouldSatisfy` ("No clause of `price` matches" `isInfixOf`)
            T.unpack msg `shouldSatisfy` (not . ("MkPmGroup" `isInfixOf`))
            T.unpack msg `shouldSatisfy` (not . ("NonExhaustivePatterns" `isInfixOf`))
          other -> expectationFailure ("Expected an error string, got " ++ show other)
        other -> expectationFailure ("Expected one result, got " ++ show other)

    -- Ruled by Meng 2026-09-29: an #ASSERT that evaluates cleanly to FALSE is a
    -- failed test, and fails the run. Without this, no script or CI job could
    -- catch a failing assertion by exit status.
    it "fails the run when an #ASSERT evaluates to false" $ do
      Output code sout _ <- runL4 bin ["run", assertFailsFixture]
      code `shouldBe` ExitFailure 1
      sout `shouldSatisfy` ("assertion satisfied" `isInfixOf`)
      sout `shouldSatisfy` ("assertion failed" `isInfixOf`)

    it "returns ok=false in JSON when an #ASSERT evaluates to false" $ do
      env <- jsonEnvelope bin ["run", assertFailsFixture, "--json"]
      objField env "ok" `shouldBe` Just (Bool False)
      case objField env "results" of
        Just (Array v) -> map (`objField` "value") (toList v) `shouldBe` [Just (Bool True), Just (Bool False)]
        other          -> expectationFailure ("Expected results array, got " ++ show other)

    it "still typechecks the failing fixture — l4 check succeeds on it" $
      expectOk bin ["check", assertFailsFixture] "Check succeeded."

    it "falls through from a bare positional argument (backward-compat)" $
      expectOk bin [cleanFixture] "Checking succeeded."

  -- The "Trace:" section of `l4 run`. `--trace full` is the default, and its
  -- help says it is "for #EVALTRACE", yet for a long time the policy behind
  -- `l4 run` collected no trace at all, so even an #EVALTRACE printed the
  -- placeholder that tells you to add an #EVALTRACE.
  describe "l4 run --trace" $ do
    let placeholder = "(no trace captured; add #EVALTRACE to the directive)"
        -- one Text per directive: everything from one "Evaluation[" to the next
        directiveBlocks sout = drop 1 (T.splitOn "Evaluation[" (T.pack sout))
        withBlocks args k = do
          Output code sout serr <- runL4 bin args
          unless (code == ExitSuccess) $
            expectationFailure ("Expected success, got " ++ show code
              ++ "\n--- stdout ---\n" ++ sout ++ "\n--- stderr ---\n" ++ serr)
          case directiveBlocks sout of
            [plainBlock, traceBlock] -> k plainBlock traceBlock
            other -> expectationFailure
              ("Expected two Evaluation blocks, got " ++ show (length other)
                ++ "\n--- stdout ---\n" ++ sout)

    it "shows an #EVALTRACE directive's trace by default, and leaves a plain #EVAL's placeholder alone" $
      withBlocks ["run", runEvalTraceFixture] \plainBlock traceBlock -> do
        -- the #EVAL: unchanged, placeholder included
        plainBlock `shouldSatisfy` ("Trace:" `T.isInfixOf`)
        plainBlock `shouldSatisfy` (T.pack placeholder `T.isInfixOf`)
        -- the #EVALTRACE: the trace itself, in the layout the goldens use
        traceBlock `shouldSatisfy` ("Trace:" `T.isInfixOf`)
        traceBlock `shouldNotSatisfy` (T.pack placeholder `T.isInfixOf`)
        traceBlock `shouldSatisfy` ("┌ doubleNot OF TRUE" `T.isInfixOf`)

    it "`--trace full` says the same as the default" $ do
      Output _ dflt _ <- runL4 bin ["run", runEvalTraceFixture]
      Output _ full _ <- runL4 bin ["run", "--trace", "full", runEvalTraceFixture]
      full `shouldBe` dflt

    it "`--trace none` prints no Trace: section for either directive" $
      withBlocks ["run", "--trace", "none", runEvalTraceFixture] \plainBlock traceBlock -> do
        plainBlock `shouldNotSatisfy` ("Trace:" `T.isInfixOf`)
        traceBlock `shouldNotSatisfy` ("Trace:" `T.isInfixOf`)
        traceBlock `shouldNotSatisfy` ("┌" `T.isInfixOf`)

    it "still reports both directives in --json" $ do
      env <- jsonEnvelope bin ["run", runEvalTraceFixture, "--json"]
      objField env "ok" `shouldBe` Just (Bool True)
      case objField env "results" of
        Just (Array v) -> length v `shouldBe` 2
        other          -> expectationFailure ("Expected results array, got " ++ show other)

    -- The trace is printed once, under Trace: on stdout. In the editor a
    -- directive's diagnostic carries its trace after its result (a line of
    -- ─────, then the trace), and `l4 run` writes the diagnostics to stderr and
    -- into the JSON "diagnostics": there they carry the result alone. Printed
    -- in both places, a trace of 1,000 calls was 10 MB on each stream.
    it "prints the trace once: on stdout, not again in the diagnostics on stderr" $ do
      Output code sout serr <- runL4 bin ["run", runEvalTraceFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("┌ doubleNot OF TRUE" `isInfixOf`)
      -- the diagnostics are still there, with the result; only the trace is not
      serr `shouldSatisfy` ("DiagnosticSeverity_Information" `isInfixOf`)
      serr `shouldNotSatisfy` ("─────" `isInfixOf`)
      serr `shouldNotSatisfy` ("doubleNot OF" `isInfixOf`)

    -- `l4 run` shows the directives of the file it is given and of no other
    -- module, so it asks the rules for a trace of that file alone
    -- ('traceOnlyIn'). What pins what:
    --   * TraceScopeSpec (jl4-lsp-test) sets the field itself and asks whether
    --     the imported module's directive HAS a trace: the rules honour it.
    --   * RunConfigSpec (this suite, inside the process) runs the rules under
    --     the config `l4 run` builds: `l4 run` asks. A trace collected for an
    --     imported module costs time and memory but changes no output, so no
    --     example that runs the binary can see it.
    --   * This example: an importing file still shows its own trace and
    --     nothing of the module it imports. Were `l4 run` to name its entry
    --     file wrongly, its own trace would be the one that went missing.
    it "shows the entry file's #EVALTRACE, and nothing of the module it imports" $ do
      Output code sout _ <- runL4 bin ["run", runEvalTraceImporterFixture]
      code `shouldBe` ExitSuccess
      T.count "Evaluation[" (T.pack sout) `shouldBe` 1
      sout `shouldSatisfy` ("┌ doubleNot OF FALSE" `isInfixOf`)
      sout `shouldNotSatisfy` ("┌ doubleNot OF TRUE" `isInfixOf`)

    -- The entry file is named to the rules by the path as given, so a path must
    -- find its own trace however it is spelled. Every other call in this suite
    -- passes a path relative to the package directory with a directory in it
    -- (`fixtureDir` is relative). These two are the other spellings: a bare
    -- file name, run from inside the fixture directory (the root directory is
    -- then "."), and an absolute path.
    it "shows the trace of a file given by a bare file name" $ do
      Output code sout _ <- runL4In (Just fixtureDir) Nothing bin ["run", "run-evaltrace.l4"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("┌ doubleNot OF TRUE" `isInfixOf`)

    it "shows the trace of a file given by an absolute path" $ do
      absFile <- makeAbsolute runEvalTraceFixture
      Output code sout _ <- runL4 bin ["run", absFile]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("┌ doubleNot OF TRUE" `isInfixOf`)

    it "`--json` keeps the trace out of its diagnostics" $ do
      env <- jsonEnvelope bin ["run", runEvalTraceFixture, "--json"]
      case objField env "diagnostics" of
        Just (Array v) -> do
          let diags = [t | String t <- toList v]
          -- the diagnostics are still there; only the trace is not
          length diags `shouldSatisfy` (> 0)
          diags `shouldSatisfy` any ("DiagnosticSeverity_Information" `T.isInfixOf`)
          diags `shouldNotSatisfy` any ("─────" `T.isInfixOf`)
        other -> expectationFailure ("Expected diagnostics array, got " ++ show other)

  describe "l4 check" $ do
    it "succeeds on a clean file" $
      expectOk bin ["check", cleanFixture] "Check succeeded."

    it "returns ok=true in JSON on a clean file" $ do
      env <- jsonEnvelope bin ["check", cleanFixture, "--json"]
      objField env "ok" `shouldBe` Just (Bool True)

    it "fails on a typecheck error" $
      expectFail bin ["check", errorFixture]

    it "returns ok=false in JSON on a typecheck error" $ do
      env <- jsonEnvelope bin ["check", errorFixture, "--json"]
      objField env "ok" `shouldBe` Just (Bool False)

    it "--max-memory sets how much is listed and how deep a rule goes" $ do
      let listed serr = length (filter ("WHEN " `isPrefixOf`) (map (dropWhile (== ' ')) (lines serr)))
          clauses serr = length (filter ("DECIDE `months between`" `isPrefixOf`) (map (dropWhile (== ' ')) (lines serr)))
      -- eleven months are missing in each of two CONSIDERs
      Output code _ usual <- runL4 bin ["check", veryLargeFixture]
      code `shouldBe` ExitSuccess
      listed usual `shouldBe` 22
      usual `shouldNotSatisfy` ("The list stops" `isInfixOf`)
      clauses usual `shouldBe` 0
      Output _ _ little <- runL4 bin ["check", veryLargeFixture, "--max-memory", "10"]
      listed little `shouldBe` 8
      length (filter ("The list stops at 4 branches. There are more." `isInfixOf`) (lines little)) `shouldBe` 2
      Output _ _ one <- runL4 bin ["check", veryLargeFixture, "--max-memory", "1"]
      one `shouldSatisfy` ("The list stops at 1 branch. There are more." `isInfixOf`)
      Output _ _ much <- runL4 bin ["check", veryLargeFixture, "--max-memory", "2000"]
      clauses much `shouldSatisfy` (> 64)
      -- ten thousand calls deep
      Output deep answer _ <- runL4 bin ["run", veryLargeFixture]
      deep `shouldBe` ExitSuccess
      answer `shouldSatisfy` ("10000" `isInfixOf`)
      forM_ [("run", ExitFailure 1), ("trace", ExitSuccess)] \ (verb, exit) -> do
        Output shallow sout serr <- runL4 bin [verb, veryLargeFixture, "--max-memory", "2"]
        shallow `shouldBe` exit
        (sout <> serr) `shouldSatisfy` ("Recursion depth of 4000" `isInfixOf`)
      -- JL4_MAX_FRAME_DEPTH wins over the option
      Output _ sout serr <- runL4WithEnvExtra [("JL4_MAX_FRAME_DEPTH", "300")] bin ["run", veryLargeFixture, "--max-memory", "2"]
      (sout <> serr) `shouldSatisfy` ("Recursion depth of 300 " `isInfixOf`)

    it "--max-memory holds for each case of l4 batch" $
      withSystemTempDirectory "l4-max-memory" \ dir -> do
        let cases = dir </> "cases.json"
        writeFile cases "[{\"n\": 3000}]"
        Output code sout _ <- runL4 bin ["batch", veryLargeFixture, "--inputs", cases]
        code `shouldBe` ExitSuccess
        sout `shouldSatisfy` ("\"result\":3000" `isInfixOf`)
        Output little answer _ <- runL4 bin ["batch", veryLargeFixture, "--inputs", cases, "--max-memory", "1"]
        little `shouldBe` ExitFailure 1
        answer `shouldSatisfy` ("Recursion depth of 2000" `isInfixOf`)

    it "fails on unparseable garbage input" $ do
      Output code _ _ <- runL4 bin ["check", garbageFixture]
      code `shouldSatisfy` (/= ExitSuccess)

    -- The two warnings of the @ref pass, as the LSP renders them (their text is
    -- quoted in doc/reference/syntax/README.md, which is the page to change
    -- with it). They are warnings, so the check still succeeds.
    it "warns about a @ref after code and a @ref with nothing after it, and still succeeds" $ do
      Output code sout serr <- runL4 bin ["check", refTrailingFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("Check succeeded." `isInfixOf`)
      let err = filter (/= '\r') serr
      err `shouldSatisfy` isInfixOf "Range:    4:18-4:49"
      err `shouldSatisfy` isInfixOf
        "This @ref (`Section 4(1)(a) of the Act`) follows code on its line, but a @ref refers to what follows it, so this one is attached to nothing. Put it on the line above `GIVETH A BOOLEAN`."
      err `shouldSatisfy` isInfixOf "Range:    8:1-8:15"
      err `shouldSatisfy` isInfixOf
        "This @ref (`Section 9`) is at the end of the file, so there is nothing after it to attach to."
      length (filter (isInfixOf "Severity: DiagnosticSeverity_Warning") (lines err)) `shouldBe` 2

    it "warns that a multi-clause DECIDE misses a case, and still succeeds" $ do
      let fixture = fixtureDir </> "multi-clause-missing.l4"
      Output code sout serr <- runL4 bin ["check", fixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("Check succeeded." `isInfixOf`)
      serr `shouldSatisfy` ("does not cover all cases" `isInfixOf`)
      serr `shouldSatisfy` ("DECIDE `price` Blue IS" `isInfixOf`)

  -- A field of an action written as a placeholder, with the spelling of a
  -- function of `prelude`. The golden suite does not hold these: a golden of a
  -- file that imports a library records the checker's log of where the library
  -- was found, which differs from one machine to the next.
  describe "an action field spelled like a function of prelude" $ do
    -- A use of the name after the pattern is the placeholder's, so it draws no
    -- error of its own, and neither does the operator it is compared by.
    it "is refused once for each rule, as a function that cannot be compared" $ do
      let fixture = fixtureDir </> "action-field-spelled-like-library-function.l4"
          occurrences needle hay = length (filter (needle `isPrefixOf`) (tails hay))
      Output code _ serr <- runL4 bin ["check", fixture]
      code `shouldBe` ExitFailure 1
      let err = filter (/= '\r') serr
      occurrences "Code:     check/action-pattern-not-comparable" err `shouldBe` 6
      occurrences "Code:" err `shouldBe` 6
      err `shouldSatisfy` isInfixOf "sum (defined at prelude.l4:"
      err `shouldSatisfy` isInfixOf "FUNCTION FROM LIST OF NUMBER TO NUMBER"
      err `shouldSatisfy` isInfixOf "count (defined at prelude.l4:"
      err `shouldSatisfy` isInfixOf "names each of these functions"
      -- Both functions called max, each with its type: two lines, in the one error.
      occurrences "max (defined at prelude.l4:" err `shouldBe` 4
      err `shouldSatisfy` isInfixOf
        "FUNCTION FROM MAYBE OF NUMBER AND MAYBE OF NUMBER TO MAYBE OF NUMBER"
      err `shouldSatisfy` isInfixOf "FUNCTION FROM NUMBER AND NUMBER TO NUMBER"

  -- An import ring used to pass `l4 check` and `l4 run` with exit 0 and "Check
  -- succeeded." printed under the cycle's own error. The engine reports the
  -- cycle as an Error on a module that is IMPORTED, not on the file named on the
  -- command line, and the verdict looked only at the named file's typecheck. A
  -- self-import is the exception: there the error lands on the entry file, so
  -- it already failed, which makes it the positive control for the rest.
  describe "a file on a ring of imports is refused, not run with the import left out" $ do
    let rule imports = unlines $
          map ("IMPORT " <>) imports <>
          [ ""
          , "@export Doubles a number"
          , "GIVEN x IS A NUMBER"
          , "GIVETH A NUMBER"
          , "DECIDE doubled x IS x TIMES 2"
          ]
        withProject act = withSystemTempDirectory "l4-import-ring" \dir -> do
          writeFile (dir </> "left.l4") (rule ["right"])
          writeFile (dir </> "right.l4") "IMPORT left\n\nDECIDE `the rate` IS 2\n"
          writeFile (dir </> "solo.l4") (rule ["solo"])
          writeFile (dir </> "plain.l4") (rule [])
          writeFile (dir </> "inputs.json") "[{\"x\": 1}]"
          act dir
        -- Found as 'locateL4Binary' finds l4, so the jl4-schema tested is the one
        -- built here: PATH can put an older install first, and one did.
        schemaGenerator = do
          fromEnv <- lookupEnv "JL4_SCHEMA_BIN"
          fromCabal <- case fromEnv of
            Just p -> pure (Just p)
            Nothing -> do
              listed <- try (readCreateProcessWithExitCode (proc "cabal" ["list-bin", "exe:jl4-schema"]) "")
              case listed :: Either IOException (ExitCode, String, String) of
                Right (ExitSuccess, out, _) -> do
                  let path = T.unpack (T.strip (T.pack out))
                  ok <- doesFileExist path
                  pure (if ok then Just path else Nothing)
                _ -> pure Nothing
          found <- maybe (findExecutable "jl4-schema") (pure . Just) fromCabal
          maybe (fail "jl4-schema not found: set JL4_SCHEMA_BIN or run this with cabal test") pure found

    it "the same rule with no ring goes through both, which is what the rest refuses" $
      withProject \dir -> do
        Output batchCode _ _ <- runL4 bin ["batch", dir </> "plain.l4", "--inputs", dir </> "inputs.json"]
        batchCode `shouldBe` ExitSuccess
        schema <- schemaGenerator
        Output schemaCode _ _ <- runL4 schema [dir </> "plain.l4"]
        schemaCode `shouldBe` ExitSuccess

    forM_ [("a ring of imports", "left.l4"), ("a self-import", "solo.l4")] \(what, file) -> do
      it ("l4 batch refuses " <> what) $
        withProject \dir -> do
          Output code sout _ <- runL4 bin ["batch", dir </> file, "--inputs", dir </> "inputs.json"]
          code `shouldBe` ExitFailure 1
          sout `shouldSatisfy` ("type checking failed" `isInfixOf`)

      it ("jl4-schema refuses " <> what) $
        withProject \dir -> do
          schema <- schemaGenerator
          Output code _ serr <- runL4 schema [dir </> file]
          code `shouldBe` ExitFailure 1
          serr `shouldSatisfy` ("Failed to parse or typecheck" `isInfixOf`)

    -- More on stderr than any platform's pipe holds, and nothing on stdout. A
    -- Windows pipe holds about 4 KB, so the ring above stopped the release build
    -- there and passed everywhere else; this one would stop it everywhere.
    it "jl4-schema refuses a ring too long for its log to fit in a pipe" $
      withSystemTempDirectory "l4-long-ring" \dir -> do
        let links = 100 :: Int
            link i = "link" <> show (i `mod` links)
        forM_ [1 .. links] \i ->
          writeFile (dir </> link i <> ".l4") ("IMPORT " <> link (i + 1) <> "\n\nDECIDE `the rate` IS 2\n")
        schema <- schemaGenerator
        finished <- timeout 60000000 (runL4 schema [dir </> link 1 <> ".l4"])
        case finished of
          Nothing -> expectationFailure "jl4-schema did not finish within a minute"
          Just (Output code _ serr) -> do
            code `shouldBe` ExitFailure 1
            length serr `shouldSatisfy` (> 65536)

  describe "l4 batch and what the export check refuses" $ do
    let withRule rule rows act = withSystemTempDirectory "l4-batch-refused" \dir -> do
          writeFile (dir </> "rule.l4") (unlines rule)
          writeFile (dir </> "rows.json") rows
          act (dir </> "rule.l4") (dir </> "rows.json")

    it "refuses an input that is a function, in the words of the check" $
      withRule
        [ "@export default r"
        , "GIVEN f IS A FUNCTION FROM NUMBER TO NUMBER"
        , "      n IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`r` MEANS f n"
        ]
        "[{\"n\":1,\"f\":1}]"
        \file rows -> do
          Output code sout serr <- runL4 bin ["batch", file, "--inputs", rows]
          code `shouldBe` ExitFailure 1
          (sout <> serr) `shouldSatisfy` ("its input `f` is a function" `isInfixOf`)
          (sout <> serr) `shouldSatisfy` (not . ("Internal error" `isInfixOf`))

    it "refuses a record with a function among its fields" $
      withRule
        [ "DECLARE Rule HAS test IS A FUNCTION FROM NUMBER TO NUMBER"
        , "@export default r"
        , "GIVEN x IS A Rule"
        , "GIVETH A NUMBER"
        , "`r` MEANS 1"
        ]
        "[{\"x\":{\"test\":1}}]"
        \file rows -> do
          Output code sout serr <- runL4 bin ["batch", file, "--inputs", rows]
          code `shouldBe` ExitFailure 1
          (sout <> serr) `shouldSatisfy` ("whose field `test` is a function" `isInfixOf`)

    -- A row's wrapper stands in the rule's own section: what an IMPORT under a
    -- heading brings in is in scope in that section only.
    it "runs a rule on a type that only the rule's section imports, whatever section comes last" $
      withRule
        [ "§ `Shapes`"
        , "IMPORT shapes"
        , "@export default The one it calls"
        , "GIVEN shape IS A Shape"
        , "GIVETH A NUMBER"
        , "`corners` shape MEANS shape's sides"
        , "§ `Colours`"
        , "IMPORT colours"
        , "`first` MEANS Red"
        ]
        "[{\"shape\":{\"sides\":4}}]"
        \file rows -> do
          writeFile (takeDirectory file </> "shapes.l4") (unlines ["DECLARE Shape HAS", "  sides IS A NUMBER"])
          writeFile (takeDirectory file </> "colours.l4") (unlines ["DECLARE Shape IS ONE OF Red, Green"])
          Output code sout _ <- runL4 bin ["batch", file, "--inputs", rows]
          sout `shouldSatisfy` ("\"result\":4" `isInfixOf`)
          code `shouldBe` ExitSuccess
          Output validated vout _ <- runL4 bin ["batch", file, "--inputs", rows, "--validate-only"]
          vout `shouldSatisfy` ("\"status\":\"valid\"" `isInfixOf`)
          validated `shouldBe` ExitSuccess

    it "refuses only the rule it is calling" $
      withRule
        [ "@export default The one it calls"
        , "GIVEN n IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`same` MEANS n"
        , ""
        , "@export Another"
        , "GIVEN f IS A FUNCTION FROM NUMBER TO NUMBER"
        , "GIVETH A NUMBER"
        , "`other` MEANS f 1"
        ]
        "[{\"n\":1}]"
        \file rows -> do
          Output code sout _ <- runL4 bin ["batch", file, "--inputs", rows]
          code `shouldBe` ExitSuccess
          sout `shouldSatisfy` ("\"status\":\"success\"" `isInfixOf`)

    -- It runs what the service would serve, so it refuses everything the check
    -- refuses, not only an input that a row cannot hold.
    it "refuses a rule that returns a DEONTIC, as the service does" $
      withRule
        [ "DECLARE Party IS ONE OF alice, bob"
        , "DECLARE Act IS ONE OF ping, pong"
        , "@export default r"
        , "GIVETH A DEONTIC Party Act"
        , "`r` MEANS PARTY alice MUST ping WITHIN 3"
        ]
        "[{}]"
        \file rows -> do
          Output code sout serr <- runL4 bin ["batch", file, "--inputs", rows]
          code `shouldBe` ExitFailure 1
          (sout <> serr) `shouldSatisfy` ("its result is a DEONTIC" `isInfixOf`)

    it "refuses a rule with an EVENT input, as the service does" $
      withRule
        [ "DECLARE Party IS ONE OF alice, bob"
        , "@export default r"
        , "GIVEN e IS AN EVENT Party Party"
        , "GIVETH A NUMBER"
        , "`r` MEANS 7"
        ]
        "[{\"e\":{\"party\":\"alice\",\"action\":\"alice\",\"at\":0}}]"
        \file rows -> do
          Output code sout serr <- runL4 bin ["batch", file, "--inputs", rows]
          code `shouldBe` ExitFailure 1
          (sout <> serr) `shouldSatisfy` ("its input `e` is an EVENT" `isInfixOf`)

  describe "jl4-schema and what the export check refuses" $ do
    let withExports act = withSystemTempDirectory "l4-schema-refused" \dir -> do
          writeFile (dir </> "exports.l4") $ unlines
            [ "@export default A rule that cannot be published"
            , "GIVEN test IS A FUNCTION FROM NUMBER TO BOOLEAN"
            , "GIVETH A BOOLEAN"
            , "`apply the test` MEANS test 1"
            , ""
            , "@export A rule that can"
            , "GIVEN n IS A NUMBER"
            , "GIVETH A NUMBER"
            , "`same number` MEANS n"
            ]
          act (dir </> "exports.l4")
        schemaGenerator =
          findExecutable "jl4-schema" >>= maybe (fail "jl4-schema is not on the PATH: run this with cabal test") pure

    it "writes no schema for an export the check refuses, and says why" $
      withExports \file -> do
        schema <- schemaGenerator
        Output code sout serr <- runL4 schema [file]
        code `shouldBe` ExitFailure 1
        sout `shouldBe` ""
        serr `shouldSatisfy` ("its input `test` is a function" `isInfixOf`)

    it "refuses it by name too" $
      withExports \file -> do
        schema <- schemaGenerator
        Output code _ serr <- runL4 schema [file, "--function", "apply the test"]
        code `shouldBe` ExitFailure 1
        serr `shouldSatisfy` ("its input `test` is a function" `isInfixOf`)

    it "writes the schema of another export of that file" $
      withExports \file -> do
        schema <- schemaGenerator
        Output code sout _ <- runL4 schema [file, "--function", "same number"]
        code `shouldBe` ExitSuccess
        sout `shouldSatisfy` ("\"n\"" `isInfixOf`)

  describe "an export whose type comes through a broken import" $
    it "is told about the import, and not that the type cannot be sent" $
      withSystemTempDirectory "l4-export-broken-import" \dir -> do
        writeFile (dir </> "a.l4") $ unlines
          [ "IMPORT b"
          , "@export r"
          , "GIVEN x IS A Mid"
          , "GIVETH A BOOLEAN"
          , "`r` MEANS TRUE"
          ]
        writeFile (dir </> "b.l4") "IMPORT c\nDECLARE Mid HAS\n  d IS A Deep\n"
        writeFile (dir </> "c.l4") "DECLARE Deep HAS\n  n IS A NUMBER\nthis does not parse (\n"
        Output code sout serr <- runL4 bin ["check", dir </> "a.l4"]
        code `shouldBe` ExitFailure 1
        (sout <> serr) `shouldSatisfy` ("has errors" `isInfixOf`)
        (sout <> serr) `shouldSatisfy` (not . ("is published with @export" `isInfixOf`))

  describe "l4 import cycles" $ do
    forM_ ["check", "run"] \cmd -> do
      it ("fails " <> cmd <> " on a 3-module import ring") $
        expectExit1 bin [cmd, cycle3Entry]

      it ("fails " <> cmd <> " on a 2-module import ring") $
        expectExit1 bin [cmd, cycle2Entry]

      it ("fails " <> cmd <> " on a self-import") $
        expectExit1 bin [cmd, selfImportEntry]

      -- The file named on the command line is not in the ring, so the error
      -- cannot land on it.
      it ("fails " <> cmd <> " when the entry file imports a ring without being in it") $
        expectExit1 bin [cmd, cycle3OutsideEntry]

      it ("reports ok=false in JSON from " <> cmd <> " on a cyclic import") $
        expectJsonNotOk bin [cmd, cycle3Entry]

    -- `l4 FILE` with no command is `l4 run FILE`.
    it "fails the bare `l4 FILE` form on a 3-module import ring" $
      expectExit1 bin [cycle3Entry]

  -- The verdict now also looks at the modules a file imports. These are the
  -- cases it must NOT turn into a failure, so that the check above cannot be
  -- satisfied by failing everything that has an IMPORT.
  describe "l4 check and run on imports that are not cycles" $ do
    it "still succeeds on a clean multi-file import" $ do
      expectOk bin ["check", cleanImportEntry] "Check succeeded."
      expectOk bin ["run", cleanImportEntry] "Checking succeeded."

    -- A warning in an imported module is a warning, as it is in the entry file.
    it "still succeeds when an imported module only warns" $ do
      expectOk bin ["check", warningImportEntry] "Check succeeded."
      expectOk bin ["run", warningImportEntry] "Checking succeeded."

    -- A failed #ASSERT is published as an Error diagnostic of the evaluator's
    -- own, which the closure's Error check leaves out. It fails the run
    -- (ruled by Meng 2026-09-29) through the directive results instead
    -- ('L4.Cli.Run.evalDirectiveFailsRun'), and every directive is still
    -- reported; the plain-text case is "fails the run on a clean FALSE
    -- #ASSERT" under `l4 run`.
    it "reports ok=false in JSON for a failed #ASSERT, with every result" $ do
      env <- jsonEnvelope bin ["run", fixtureDir </> "assert-clean.l4", "--json"]
      objField env "ok" `shouldBe` Just (Bool False)
      case objField env "results" of
        Just (Array v) -> v `shouldSatisfy` (not . null)
        other          -> expectationFailure ("Expected results array, got " ++ show other)

  -- Not a ring, but the same blind spot: the entry file typechecks against the
  -- modules it imports, and an error INSIDE one of them, or an IMPORT that
  -- finds no module at all, did not fail the run. In each case the entry file is
  -- fine and uses nothing from the import, so only the import's own error can
  -- fail it. The unresolved IMPORT is reported as a module that could not be
  -- found, and not also as a module that depends on itself.
  describe "l4 check and run on an import that cannot be loaded" $
    forM_ [ ("a type error in an imported module", brokenImportEntry)
          , ("a syntax error in an imported module", syntaxImportEntry)
          , ("an unclosed string in an imported module", lexImportEntry)
          , ("an IMPORT that resolves to no module", missingImportEntry)
          ] \(what, entry) ->
      forM_ ["check", "run"] \cmd -> do
        it ("fails " <> cmd <> " on " <> what) $
          expectExit1 bin [cmd, entry]

        it ("reports ok=false in JSON from " <> cmd <> " on " <> what) $
          expectJsonNotOk bin [cmd, entry]

  -- smucclaw/l4-ide#1025. A file whose import has errors typechecks against
  -- what that import did provide, but the import itself is not evaluated, so
  -- every #EVAL and #ASSERT that read a name from it answered "Internal error:
  -- ... is not in scope. Please report this as a bug.", which buried the error
  -- in the import. Such a file is not evaluated at all now, as a file with an
  -- error of its own is not, and each command that evaluates says why it
  -- stopped. The controls, the same files over a clean import and a file over
  -- an import that only warns, are still evaluated.
  describe "a file whose import has errors is not evaluated (#1025)" $ do
    mRepl <- runIO locateReplBinary
    let errDir = fixtureDir </> "imports-error-eval"
        okDir = fixtureDir </> "imports-ok-eval"
        both :: Output -> String
        both o = filter (/= '\r') (o.outStdout <> o.outStderr)
        noInternalError :: String -> Expectation
        noInternalError out = do
          out `shouldNotSatisfy` isInfixOf "Internal error"
          out `shouldNotSatisfy` isInfixOf "eval/internal-error"
        withRepl act = maybe (pendingWith "jl4-repl was not found: set L4_REPL_BIN, or build it with `cabal build jl4-repl`") act mRepl
        -- The REPL keeps a history file in the directory it runs in, and an
        -- IMPORT on a line resolves from there, so it runs in a copy, of each
        -- file under the name given, with main.l4 loaded.
        session repl files queries = withSystemTempDirectory "l4-repl-imports" \work -> do
          forM_ files \(from, to) -> copyFile from (work </> to)
          replSessionFor work repl (work </> "main.l4") queries
        libAndMain dir = [(dir </> f, f) | f <- ["lib.l4", "main.l4"]]
        replQueries = ["`the answer`", "1 PLUS 1", ":trace `the answer`", ":traceascii `the answer`"]
        -- What the REPL says, on loading main.l4 and for each line, while a
        -- module it imports has errors: which modules, and what is wrong with
        -- each, then the advice. This REPL does not see a change to a file it
        -- has already checked, even on :reload or :reset (measured
        -- 2026-12-09), so the advice is to start it again.
        fileMessageFor :: T.Text -> T.Text
        fileMessageFor modules = "This file imports " <> modules <> ", so nothing is evaluated; `l4 check` on the file shows the errors." <> restartAdvice
        restartAdvice = " If you have fixed that since, start the REPL again: it does not see a change to a file it has already checked, even on `:reload` or `:reset`."
        fileMessage = fileMessageFor "`lib`, which has errors"
        -- Draw the decision graph of `we agree` in ladder.l4 from its lens,
        -- then ask the language server to evaluate the call in it to a rule
        -- in lib, with TRUE: the answer, or the error.
        evalAppIn dir = withOpenDocument bin (dir </> "ladder.l4") \uri _notify request -> do
          lenses <- request "textDocument/codeLens" (Aeson.object ["textDocument" Aeson..= Aeson.object ["uri" Aeson..= uri]])
          let lensArgs =
                [ toList args
                | Just (Array ls) <- [lenses >>= (`objField` "result")]
                , lens <- toList ls
                , Just (String "Decision graph") <- [lens `objField` "command" >>= (`objField` "title")]
                , Just (Array args) <- [lens `objField` "command" >>= (`objField` "arguments")]
                ]
          case lensArgs of
            (args@(verDocId : _) : _) -> do
              drawn <- request "workspace/executeCommand"
                (Aeson.object ["command" Aeson..= ("l4.visualize" :: T.Text), "arguments" Aeson..= args])
              case drawn >>= (`objField` "result") >>= firstCall of
                Just appId -> do
                  answer <- request "l4/evalApp" (Aeson.object
                    ["appExpr" Aeson..= appId, "args" Aeson..= [String "TrueV"], "verDocId" Aeson..= verDocId])
                  pure (answer >>= \a -> a `objField` "result" <|> a `objField` "error")
                Nothing -> expectationFailure ("no call in the decision graph: " <> show drawn) >> pure Nothing
            _ -> expectationFailure ("no decision graph lens: " <> show lenses) >> pure Nothing
        -- The id of the first call ("App") node in a drawn decision graph.
        firstCall :: Value -> Maybe Value
        firstCall = \case
          Object o
            | Just (String "App") <- KeyMap.lookup "$type" o -> KeyMap.lookup "id" o
            | otherwise -> foldr ((<|>) . firstCall) Nothing (KeyMap.elems o)
          Array xs -> foldr ((<|>) . firstCall) Nothing (toList xs)
          _ -> Nothing

    forM_ [ ("main.l4", "reads a name from it", "The imported module lib has errors")
          , ("plain.l4", "reads nothing from it", "The imported module lib has errors")
          , ("top.l4", "reaches it through another import", "The imported module mid imports a module with errors.")
          ] \(file, how, importError) ->
      it ("l4 run evaluates nothing in a file that " <> how <> ", and reports both errors") $ do
        o <- runL4 bin ["run", errDir </> file]
        o.outExit `shouldBe` ExitFailure 1
        noInternalError (both o)
        both o `shouldNotSatisfy` isInfixOf "Evaluation["
        both o `shouldSatisfy` isInfixOf importError
        both o `shouldSatisfy` isInfixOf "The second argument of PLUS is expected to be of type"

    it "l4 run --json reports no results for it, ok=false and both errors" $ do
      env <- jsonEnvelope bin ["run", errDir </> "main.l4", "--json"]
      objField env "ok" `shouldBe` Just (Bool False)
      objField env "results" `shouldBe` Just (Array mempty)
      let diags = BSL8.unpack (Aeson.encode (objField env "diagnostics"))
      diags `shouldSatisfy` isInfixOf "import/module-has-errors"
      diags `shouldSatisfy` isInfixOf "check/type-mismatch"
      diags `shouldNotSatisfy` isInfixOf "eval/internal-error"

    it "l4 check fails on it, with the IMPORT's error and the module's, as before" $ do
      o <- runL4 bin ["check", errDir </> "main.l4"]
      o.outExit `shouldBe` ExitFailure 1
      both o `shouldSatisfy` isInfixOf "The imported module lib has errors (line 6: The second argument of PLUS is expected to be of type)"
      both o `shouldSatisfy` isInfixOf "check/type-mismatch"

    -- The third form of the error on an IMPORT: the module does not parse.
    it "l4 run evaluates nothing in a file whose import does not parse, and says the module could not be checked" $ do
      o <- runL4 bin ["run", fixtureDir </> "imports-unparsable" </> "main.l4"]
      o.outExit `shouldBe` ExitFailure 1
      both o `shouldNotSatisfy` isInfixOf "Evaluation["
      both o `shouldSatisfy` isInfixOf "The imported module garbled could not be checked; see the errors in it."
      both o `shouldSatisfy` isInfixOf "parse/unexpected-WITH"

    it "l4 trace fails on it and says that evaluation failed" $ do
      o <- runL4 bin ["trace", errDir </> "trace.l4"]
      o.outExit `shouldBe` ExitFailure 1
      noInternalError (both o)
      both o `shouldSatisfy` isInfixOf "evaluation failed"

    forM_ ["prove", "coverage"] \cmd ->
      it ("l4 " <> cmd <> " refuses it, with the IMPORT's error, as it refuses a file that does not typecheck") $ do
        o <- runL4 bin [cmd, errDir </> "duty.l4"]
        o.outExit `shouldBe` ExitFailure 1
        noInternalError (both o)
        both o `shouldSatisfy` isInfixOf "import/module-has-errors"

    it "l4 batch refuses it before evaluating a row" $ do
      o <- runL4 bin ["batch", errDir </> "export.l4", "--inputs", errDir </> "inputs.json"]
      o.outExit `shouldBe` ExitFailure 1
      noInternalError (both o)
      o.outStdout `shouldSatisfy` isInfixOf "type checking failed"
      o.outStdout `shouldNotSatisfy` isInfixOf "\"status\""

    it "the language server's l4/evalApp evaluates no call in the decision graph of a rule in it" $ do
      answer <- evalAppIn errDir
      let said = maybe "" (BSL8.unpack . Aeson.encode) answer
      said `shouldNotSatisfy` isInfixOf "Internal error"
      said `shouldSatisfy` isInfixOf "A module this file imports has errors, so nothing is evaluated"

    it "the REPL evaluates no line of it, and names the module that stops it, on loading the file and for each line" $ withRepl \repl -> do
      (loaded, rs) <- session repl (libAndMain errDir) replQueries
      loaded `shouldSatisfy` T.isSuffixOf ("Error loading file: " <> fileMessage)
      rs `shouldBe` replicate (length replQueries) fileMessage

    it "the REPL names every module that stops it, and what is wrong with each, a ring of imports among them" $ withRepl \repl -> do
      (two, _) <- session repl ([(errDir </> f, f) | f <- ["lib.l4", "mid.l4"]] <> [(errDir </> "two.l4", "main.l4")]) ["1 PLUS 1"]
      two `shouldSatisfy` T.isSuffixOf ("Error loading file: " <> fileMessageFor "`lib`, which has errors, and `mid`, which imports a module with errors")
      let cyc = fixtureDir </> "cycle-eval"
      (ring, _) <- session repl [(cyc </> "ra.l4", "ra.l4"), (cyc </> "rb.l4", "rb.l4"), (cyc </> "outside.l4", "main.l4")] ["1 PLUS 1"]
      ring `shouldSatisfy` T.isSuffixOf ("Error loading file: " <> fileMessageFor "`ra`, which is in a ring of imports: ra.l4 -> rb.l4 -> ra.l4")

    -- A module that :import added stops every line too, though the loaded
    -- file's own imports are clean, and `l4 check` on the file passes; so the
    -- REPL says that :import added it, and :reset gets past it. It is told
    -- apart by where its IMPORT is, not by its spelling, so a name in
    -- backticks and a comment after the name do not hide it.
    it "the REPL names a module that :import added and that has errors, and evaluates again after :reset" $ withRepl \repl -> do
      (_, rs) <- session repl (libAndMain okDir <> [(errDir </> "lib.l4", "broken.l4"), (errDir </> "lib.l4", "my-broken.l4")])
        [ ":import broken", "1 PLUS 1", ":reset", "1 PLUS 1"
        , ":import `my-broken`", "1 PLUS 1", ":reset"
        , ":import broken -- my lib", "1 PLUS 1"
        ]
      let refusal name = "`:import` added `" <> name <> "`, which has errors, so nothing is evaluated; `:imports` lists what `:import` added, and `:reset` removes it." <> restartAdvice
      case rs of
        [added, refused, reset, again, addedQuoted, refusedQuoted, _, addedNoted, refusedNoted] -> do
          added `shouldBe` "Added: IMPORT broken"
          refused `shouldBe` refusal "broken"
          reset `shouldSatisfy` T.isPrefixOf "REPL reset."
          again `shouldBe` "2"
          addedQuoted `shouldBe` "Added: IMPORT `my-broken`"
          refusedQuoted `shouldBe` refusal "my-broken"
          addedNoted `shouldBe` "Added: IMPORT broken -- my lib"
          refusedNoted `shouldBe` refusal "broken"
        _ -> expectationFailure ("nine replies were expected, not " <> show rs)

    -- A file that imports a ring of imports without being in it is checked
    -- without the ring, and was evaluated; it is not now. A file on the ring
    -- has no typecheck, and never was.
    it "l4 run evaluates nothing in a file that imports a ring of imports" $ do
      o <- runL4 bin ["run", fixtureDir </> "cycle-eval" </> "outside.l4"]
      o.outExit `shouldBe` ExitFailure 1
      both o `shouldNotSatisfy` isInfixOf "Evaluation["
      both o `shouldSatisfy` isInfixOf "import/cycle"

    it "l4 run evaluates nothing in a file on a ring of imports, as before" $ do
      o <- runL4 bin ["run", fixtureDir </> "cycle-eval" </> "ra.l4"]
      o.outExit `shouldBe` ExitFailure 1
      both o `shouldNotSatisfy` isInfixOf "Evaluation["
      both o `shouldSatisfy` isInfixOf "import/cycle"

    -- A line's file is written to the directory the REPL was started in,
    -- where the loaded file's IMPORT finds no module, and an IMPORT that finds
    -- no module does not stop evaluation; a line used to be evaluated there
    -- while the load said nothing would be. A clean import, so started, still
    -- lets a line that reads nothing from it be evaluated.
    it "the REPL evaluates no line of it when started from another directory, and still evaluates one over a clean import" $ withRepl \repl -> do
      let elsewhere dir = withSystemTempDirectory "l4-repl-imports" \work -> do
            createDirectoryIfMissing True (work </> "sub")
            forM_ ["lib.l4", "main.l4"] \f -> copyFile (dir </> f) (work </> "sub" </> f)
            replSessionFor work repl (work </> "sub" </> "main.l4") ["1 PLUS 1", ":trace 1 PLUS 1", ":traceascii 1 PLUS 1"]
      (loaded, rs) <- elsewhere errDir
      loaded `shouldSatisfy` T.isSuffixOf ("Error loading file: " <> fileMessage)
      rs `shouldBe` replicate 3 fileMessage
      (loadedOk, rsOk) <- elsewhere okDir
      loadedOk `shouldSatisfy` T.isSuffixOf "File loaded successfully."
      take 1 rsOk `shouldBe` ["2"]

    -- A file on a ring of imports has an error of its own, the one on its
    -- IMPORT, and that error is all a line's file would carry; from another
    -- directory its IMPORT finds no module, so a line used to be evaluated.
    it "the REPL evaluates no line of a file on a ring of imports when started from another directory" $ withRepl \repl ->
      withSystemTempDirectory "l4-repl-imports" \work -> do
        createDirectoryIfMissing True (work </> "sub")
        forM_ ["ra.l4", "rb.l4"] \f -> copyFile (fixtureDir </> "cycle-eval" </> f) (work </> "sub" </> f)
        (_, rs) <- replSessionFor work repl (work </> "sub" </> "ra.l4") ["1 PLUS 1", ":trace 1 PLUS 1", ":traceascii 1 PLUS 1"]
        rs `shouldBe` replicate 3 (fileMessageFor "`rb`, which is in a ring of imports: rb.l4 -> ra.l4 -> rb.l4")

    -- The other error on an IMPORT does not stop evaluation: the IMPORT finds
    -- no module, and says so; the rest of the file is still evaluated.
    it "l4 run still evaluates a file whose only import error is an IMPORT that finds no module" $ do
      o <- runL4 bin ["run", fixtureDir </> "imports-missing" </> "eval.l4"]
      o.outExit `shouldBe` ExitFailure 1
      both o `shouldSatisfy` isInfixOf "I could not find a module with this name: nosuchmodule"
      both o `shouldSatisfy` isInfixOf "Result:\n  2\n"

    -- The same, one module down: lib is fine except for an IMPORT that finds
    -- no module, and a file that imports lib is evaluated as it was. The error
    -- on its IMPORT of lib still says that lib imports a module with errors,
    -- as before; what stops evaluation is an error in a module, or a ring of
    -- imports, and lib has neither.
    let belowDir = fixtureDir </> "imports-missing-below"
        belowImportError = "The imported module lib imports a module with errors."
    it "l4 run still evaluates a file whose import has an IMPORT that finds no module" $ do
      o <- runL4 bin ["run", belowDir </> "main.l4"]
      o.outExit `shouldBe` ExitFailure 1
      noInternalError (both o)
      both o `shouldSatisfy` isInfixOf "I could not find a module with this name: nosuchmodule"
      both o `shouldSatisfy` isInfixOf belowImportError
      both o `shouldSatisfy` isInfixOf "Result:\n  42\n"
      both o `shouldSatisfy` isInfixOf "assertion satisfied"

    it "l4 run still evaluates a file two imports down from an IMPORT that finds no module" $ do
      o <- runL4 bin ["run", belowDir </> "top.l4"]
      o.outExit `shouldBe` ExitFailure 1
      noInternalError (both o)
      both o `shouldSatisfy` isInfixOf "Result:\n  43\n"

    it "l4 batch still evaluates a row of a file whose import has an IMPORT that finds no module" $ do
      o <- runL4 bin ["batch", belowDir </> "export.l4", "--inputs", belowDir </> "inputs.json"]
      o.outStdout `shouldNotSatisfy` isInfixOf "type checking failed"
      o.outStdout `shouldSatisfy` isInfixOf "\"result\":43"

    it "the language server's l4/evalApp still evaluates a call over a module with an IMPORT that finds no module" $ do
      answer <- evalAppIn belowDir
      (answer >>= (`objField` "value")) `shouldBe` Just (String "TrueV")

    it "the REPL still evaluates every line over a module with an IMPORT that finds no module" $ withRepl \repl -> do
      (loaded, rs) <- session repl (libAndMain belowDir) replQueries
      loaded `shouldSatisfy` T.isSuffixOf "File loaded successfully."
      take 2 rs `shouldBe` ["42", "2"]
      mapM_ (`shouldSatisfy` T.isInfixOf "42") (drop 2 rs)

    -- The controls.
    it "still evaluates a file whose import is clean" $ do
      o <- runL4 bin ["run", okDir </> "main.l4"]
      o.outExit `shouldBe` ExitSuccess
      both o `shouldSatisfy` isInfixOf "Result:\n  42\n"
      both o `shouldSatisfy` isInfixOf "assertion satisfied"

    it "still evaluates a line that reads nothing from a clean import" $ do
      o <- runL4 bin ["run", okDir </> "plain.l4"]
      o.outExit `shouldBe` ExitSuccess
      both o `shouldSatisfy` isInfixOf "Result:\n  2\n"

    it "still evaluates a file whose import only warns" $ do
      o <- runL4 bin ["run", fixtureDir </> "imports-warning" </> "eval.l4"]
      o.outExit `shouldBe` ExitSuccess
      both o `shouldSatisfy` isInfixOf "Result:\n  1\n"

    it "still traces, proves and covers over a clean import" $ do
      traced <- runL4 bin ["trace", okDir </> "trace.l4"]
      traced.outExit `shouldBe` ExitSuccess
      -- the traced directive's value, 42 PLUS 1, at the root of its graph
      traced.outStdout `shouldSatisfy` isInfixOf "\\n43\""
      proved <- runL4 bin ["prove", okDir </> "duty.l4"]
      proved.outExit `shouldBe` ExitSuccess
      proved.outStdout `shouldSatisfy` isInfixOf "1 decided by the evaluator"
      covered <- runL4 bin ["coverage", okDir </> "duty.l4"]
      covered.outExit `shouldBe` ExitSuccess
      covered.outStdout `shouldSatisfy` isInfixOf "2 witnessed"
      mapM_ (noInternalError . both) [traced, proved, covered]

    it "still runs l4 batch over a clean import" $ do
      o <- runL4 bin ["batch", okDir </> "export.l4", "--inputs", okDir </> "inputs.json"]
      o.outExit `shouldBe` ExitSuccess
      o.outStdout `shouldSatisfy` isInfixOf "\"result\":43"

    it "the language server's l4/evalApp still evaluates a call over a clean import" $ do
      answer <- evalAppIn okDir
      (answer >>= (`objField` "value")) `shouldBe` Just (String "TrueV")

    it "the REPL still evaluates every line over a clean import" $ withRepl \repl -> do
      (loaded, rs) <- session repl (libAndMain okDir) replQueries
      loaded `shouldSatisfy` T.isSuffixOf "File loaded successfully."
      take 2 rs `shouldBe` ["42", "2"]
      mapM_ (`shouldSatisfy` T.isInfixOf "42") (drop 2 rs)

  -- smucclaw/l4-ide#1080: capitals count in a module name. `IMPORT dayDate`
  -- does not load `daydate.l4`, whatever the disk, and the error says what to
  -- type. Every example writes its files into a fresh temporary folder, so the
  -- repository tracks no file whose name differs from a module only in
  -- capitals. This suite runs on Linux in PR CI and on macOS and Windows in
  -- the release workflow; each example says what it proves on which.
  describe "l4 IMPORT: capitals count in a module name (#1080)" $ do
    let sandbox name files act = withSystemTempDirectory name \dir -> do
          mapM_ (\(nm, body) -> writeFile (dir </> nm) body) files
          act dir
        checkIn dir = do
          absDir <- makeAbsolute dir
          runL4EmbeddedOnlyIn (Just absDir) bin ["check", "main.l4"]
        dayDateHint =
          "Capital letters count in a module name: `dayDate` and `daydate` are different names. Did you mean `daydate`?"
        helperHint =
          "Capital letters count in a module name: `Helper` and `helper` are different names. Did you mean `helper`?"
        occurrences needle hay = length (filter (needle `isPrefixOf`) (tails hay))
        helper = "DECIDE helperValue IS 42\n"

    -- Linux: the embedded tier refused `dayDate` before the rule too, so the
    -- exit code proves nothing there and the hint line is the evidence.
    it "names the stdlib spelling when only the capitals differ" $
      sandbox "l4-1080-embedded" [("main.l4", "IMPORT dayDate\n")] \dir -> do
        Output code _ serr <- checkIn dir
        code `shouldNotBe` ExitSuccess
        serr `shouldSatisfy` ("I could not find a module with this name: dayDate" `isInfixOf`)
        serr `shouldSatisfy` (dayDateHint `isInfixOf`)

    -- Linux: the folder JL4_LIBRARY_PATH names was already exact there, so the
    -- hint is the evidence; macOS and Windows: this run exited 0 before the
    -- rule, loading `daydate.l4` under the name `dayDate.l4`.
    it "refuses it through JL4_LIBRARY_PATH as well, with the same hint" $
      sandbox "l4-1080-envpath" [("main.l4", "IMPORT dayDate\n")] \dir -> do
        absDir <- makeAbsolute dir
        libs <- makeAbsolute (".." </> "jl4-core" </> "libraries")
        parentEnv <- getEnvironment
        let childEnv = ("JL4_LIBRARY_PATH", libs) : ("XDG_DATA_HOME", absDir </> "no-xdg")
              : filter (\ (k, _) -> k `notElem` ["JL4_LIBRARY_PATH", "XDG_DATA_HOME"]) parentEnv
        Output code _ serr <- runL4In (Just absDir) (Just childEnv) bin ["check", "main.l4"]
        code `shouldNotBe` ExitSuccess
        serr `shouldSatisfy` (dayDateHint `isInfixOf`)

    -- Linux: the hint is the evidence; macOS and Windows: this exited 0.
    it "refuses a project file whose name differs from the IMPORT only in capitals" $
      sandbox "l4-1080-sibling" [("helper.l4", helper), ("main.l4", "IMPORT Helper\n#EVAL helperValue\n")] \dir -> do
        Output code _ serr <- checkIn dir
        code `shouldNotBe` ExitSuccess
        serr `shouldSatisfy` (helperHint `isInfixOf`)

    -- macOS and Windows: two spellings used to load the one file twice, and
    -- every name it defines became ambiguous ("multiple definitions",
    -- naming `Helper.l4` and `helper.l4`). Linux: the hint is the evidence.
    it "does not load one file twice under two spellings" $
      sandbox "l4-1080-twice" [("helper.l4", helper), ("main.l4", "IMPORT Helper\nIMPORT helper\n#EVAL helperValue\n")] \dir -> do
        Output _ _ serr <- checkIn dir
        serr `shouldSatisfy` (not . ("multiple definitions" `isInfixOf`))
        occurrences helperHint serr `shouldSatisfy` (>= 1)

    -- The skipped-variant warning. Linux: this resolved to
    -- the embedded `math` silently before, so the warning is the evidence;
    -- macOS and Windows: `Math.l4` was used, with the shadow warning.
    it "warns, once, when a file is passed over because of its capitals" $
      sandbox "l4-1080-skipped" [("Math.l4", "DECIDE siblingMarker IS 11\n"), ("main.l4", "IMPORT math\n#EVAL 1 PLUS 1\n")] \dir -> do
        Output code _ serr <- checkIn dir
        code `shouldBe` ExitSuccess
        -- The log line, counted with its prefix: "once" is about the log.
        let first = "Warning | [Import Resolution] `IMPORT math` did not use `Math.l4` beside the importing file, because capital letters count in a module name: `Math` and `math` are different names."
        occurrences first serr `shouldBe` 1
        serr `shouldSatisfy` ("It used the standard library's `math` instead." `isInfixOf`)
        serr `shouldSatisfy` (not . ("Multiple differing copies" `isInfixOf`))

    -- The control for it: a variant ranked BELOW the copy used could not have
    -- won under any rule, so nothing was passed over and nothing is said.
    it "says nothing about a variant below the copy it used" $
      sandbox "l4-1080-below" [("zzmod.l4", "DECIDE zzValue IS 1\n"), ("main.l4", "IMPORT zzmod\n#EVAL zzValue\n")] \dir -> do
        absDir <- makeAbsolute dir
        let store = absDir </> "xdg" </> "jl4" </> "libraries"
        createDirectoryIfMissing True store
        writeFile (store </> "Zzmod.l4") "DECIDE zzValue IS 2\n"
        Output code _ serr <- runL4WithXdgHomeIn (Just absDir) (absDir </> "xdg") bin ["check", "main.l4"]
        code `shouldBe` ExitSuccess
        serr `shouldSatisfy` (not . ("did not use" `isInfixOf`))

    -- `Math.l4` that writes `IMPORT math` passes over only itself. It is told
    -- that, and that a module cannot import itself, and is never told to
    -- change the IMPORT to `Math` or to rename itself to `math.l4`. macOS: an
    -- `l4` from before the rule loaded the file as its own import and failed
    -- with a GraphException (measured 2026-11-21 UTC on HFS+). Linux: the
    -- warning is the evidence.
    it "tells a file that imports its own name under other capitals what is true" $
      sandbox "l4-1080-self-warn" [("Math.l4", "IMPORT math\n#EVAL 1 PLUS 1\n")] \dir -> do
        absDir <- makeAbsolute dir
        Output code _ serr <- runL4EmbeddedOnlyIn (Just absDir) bin ["check", "Math.l4"]
        code `shouldBe` ExitSuccess
        serr `shouldSatisfy` ("Warning | [Import Resolution] `IMPORT math` did not use `Math.l4`, which is the importing file itself: `math` differs from `Math`, the name of this file's own module, only in its capitals." `isInfixOf`)
        serr `shouldSatisfy` ("It used the standard library's `math` instead." `isInfixOf`)
        serr `shouldSatisfy` ("If you meant this file, remove the IMPORT: a module cannot import itself, and a file's own definitions need no IMPORT. If you meant the standard library's `math`, nothing needs to change." `isInfixOf`)
        serr `shouldSatisfy` (not . ("change the IMPORT to" `isInfixOf`))
        serr `shouldSatisfy` (not . ("rename the file" `isInfixOf`))

    -- `currency`, in the embedded library, writes `IMPORT
    -- jurisdiction`. A user's `Jurisdiction.l4` in the project root is kept
    -- from that import, and nothing tells the user to change an IMPORT they
    -- did not write.
    it "says nothing about an IMPORT written inside the standard library" $
      sandbox "l4-1080-stdlib-import" [("Jurisdiction.l4", "DECIDE userMarker IS 1\n"), ("main.l4", "IMPORT currency\n#EVAL 1 PLUS 1\n")] \dir -> do
        Output code _ serr <- checkIn dir
        code `shouldBe` ExitSuccess
        serr `shouldSatisfy` (not . ("did not use" `isInfixOf`))

    -- `rates.L4` beside `IMPORT rates`: the file is there, and no spelling of
    -- the IMPORT reaches it, because an IMPORT names no ending. The error
    -- says so and says to rename it, on every disk: a case-insensitive disk
    -- answers yes for `rates.l4` and the listing refuses it, a case-sensitive
    -- one answers no and the listing finds it.
    it "names a file whose name ends in .L4 and says to rename it" $
      sandbox "l4-1080-wrong-ending" [("rates.L4", "DECIDE rate IS 3\n"), ("main.l4", "IMPORT rates\n")] \dir -> do
        Output code _ serr <- checkIn dir
        code `shouldNotBe` ExitSuccess
        serr `shouldSatisfy` ("I could not find a module with this name: rates" `isInfixOf`)
        serr `shouldSatisfy` ("`IMPORT rates` cannot use `rates.L4`, because a module's file name must end in `.l4`, in small letters. To use that file, rename it to `rates.l4`." `isInfixOf`)
        serr `shouldSatisfy` (not . ("Capital letters count" `isInfixOf`))

    -- The same, with capitals wrong too, and beside the line for a file that
    -- only differs in its capitals: two lines, each for its own file. The
    -- files are in two folders, because a case-insensitive disk holds only
    -- one of `Rates.L4` and `RATES.l4` in one.
    it "gives each its own line when one file has the wrong capitals and another the wrong ending" $
      sandbox "l4-1080-two-lines" [("Rates.L4", "DECIDE rate IS 3\n"), ("main.l4", "IMPORT rates\n")] \dir -> do
        absDir <- makeAbsolute dir
        let store = absDir </> "xdg" </> "jl4" </> "libraries"
        createDirectoryIfMissing True store
        writeFile (store </> "RATES.l4") "DECIDE rate IS 4\n"
        Output code _ serr0 <- runL4WithXdgHomeIn (Just absDir) (absDir </> "xdg") bin ["check", "main.l4"]
        code `shouldNotBe` ExitSuccess
        -- the capitals line comes first, then the line for the ending (a
        -- diagnostic's message is printed indented); on Windows each line
        -- also ends in a carriage return, which is dropped
        let serr = filter (/= '\r') serr0
        serr `shouldSatisfy` (("Capital letters count in a module name: `rates` and `RATES` are different names. Did you mean `RATES`?\n    \
                              \`IMPORT rates` cannot use `Rates.L4`, because a module's file must be named exactly `rates.l4`, and capitals count. To use that file, rename it to `rates.l4`.") `isInfixOf`)

    -- The control: a file that is not a module file under any name says nothing.
    it "says nothing about a file with another ending" $
      sandbox "l4-1080-other-ending" [("rates.txt", "notes\n"), ("main.l4", "IMPORT rates\n")] \dir -> do
        Output code _ serr <- checkIn dir
        code `shouldNotBe` ExitSuccess
        serr `shouldSatisfy` ("I could not find a module with this name: rates" `isInfixOf`)
        serr `shouldSatisfy` (not . ("cannot use" `isInfixOf`))

    -- The control: a name with no near twin gets the message it always had.
    it "adds nothing to the message when no module is that close" $
      sandbox "l4-1080-control" [("main.l4", "IMPORT zzNothingLikeIt\n")] \dir -> do
        Output code _ serr <- checkIn dir
        code `shouldNotBe` ExitSuccess
        serr `shouldSatisfy` ("I could not find a module with this name: zzNothingLikeIt" `isInfixOf`)
        serr `shouldSatisfy` (not . ("Capital letters count" `isInfixOf`))

    -- A file is never offered itself: `Foo.l4` told "Did you mean `Foo`?" would
    -- import itself. It is told what is true instead. macOS: an `l4` from
    -- before the rule loaded the file as its own import and failed with a
    -- GraphException (measured on HFS+ for `Zzself.l4` and for this `Foo.l4` on
    -- 2026-11-21 UTC, and on APFS for `Zzself.l4`). Linux: the line is the
    -- evidence.
    it "tells a file whose IMPORT is its own name under other capitals that it cannot import itself" $
      sandbox "l4-1080-self" [("Foo.l4", "IMPORT foo\n")] \dir -> do
        absDir <- makeAbsolute dir
        Output code _ serr <- runL4EmbeddedOnlyIn (Just absDir) bin ["check", "Foo.l4"]
        code `shouldNotBe` ExitSuccess
        serr `shouldSatisfy` ("I could not find a module with this name: foo" `isInfixOf`)
        serr `shouldSatisfy` ("`foo` differs from `Foo`, the name of this file's own module, only in its capitals. If you meant this file, remove the IMPORT: a module cannot import itself, and a file's own definitions need no IMPORT." `isInfixOf`)
        serr `shouldSatisfy` (not . ("Did you mean" `isInfixOf`))
        serr `shouldSatisfy` (not . ("GraphException" `isInfixOf`))

  -- `l4 deploy` and `l4 redeploy` refuse a file for the reasons `l4 check`
  -- does, and say so before they touch the network. Nothing listens on the
  -- discard port, so a command that gets past the local check stops at the
  -- first request with "Could not reach", and one that refuses never gets that
  -- far. The refusal carries the same diagnostics `l4 check` prints.
  describe "l4 deploy and redeploy refuse what l4 check refuses" $ do
    let noServer = ["--server", "http://127.0.0.1:9"]
        refusal = "doesn't typecheck; fix it before deploying (see `l4 check`)."
        errorLabel = "Severity: DiagnosticSeverity_Error"
        textBefore needle = go []
          where
            go acc s
              | needle `isPrefixOf` s = Just (reverse acc)
              | otherwise = case s of
                  [] -> Nothing
                  c : cs -> go (c : acc) cs

    forM_ [ ("a type error in an imported module", brokenImportEntry)
          , ("a syntax error in an imported module", syntaxImportEntry)
          , ("an unclosed string in an imported module", lexImportEntry)
          , ("an IMPORT that resolves to no module", missingImportEntry)
          , ("a 3-module import ring", cycle3Entry)
          , ("a file that imports a ring without being in it", cycle3OutsideEntry)
          , ("a 2-module import ring", cycle2Entry)
          , ("a self-import", selfImportEntry)
          ] \(what, entry) ->
      forM_ ["deploy", "redeploy"] \cmd ->
        it ("refuses " <> cmd <> " of " <> what <> ", with the diagnostics, before the network") $ do
          Output check _ _ <- runL4 bin ["check", entry]
          check `shouldBe` ExitFailure 1
          Output code sout serr0 <- runL4 bin ([cmd, entry] ++ noServer)
          let serr = filter (/= '\r') serr0
          code `shouldBe` ExitFailure 1
          sout `shouldBe` ""
          serr `shouldSatisfy` isInfixOf refusal
          serr `shouldNotSatisfy` isInfixOf "Could not reach"
          -- The error comes first, then the refusal that says what to do.
          case textBefore refusal serr of
            Just printed -> printed `shouldSatisfy` isInfixOf errorLabel
            Nothing -> expectationFailure ("no refusal in:\n" ++ serr)

    -- The guards: a file `l4 check` accepts, and one it accepts with a warning
    -- from an imported module, must get past the local check, or the refusal
    -- above could be satisfied by refusing every file that has an IMPORT.
    forM_ [ ("a clean multi-file import", cleanImportEntry)
          , ("an imported module that only warns", warningImportEntry)
          ] \(what, entry) ->
      forM_ ["deploy", "redeploy"] \cmd ->
        it ("lets " <> cmd <> " of " <> what <> " past the local check") $ do
          Output check _ _ <- runL4 bin ["check", entry]
          check `shouldBe` ExitSuccess
          Output code _ serr <- runL4 bin ([cmd, entry] ++ noServer)
          code `shouldBe` ExitFailure 1
          serr `shouldSatisfy` isInfixOf "Could not reach http://127.0.0.1:9"
          serr `shouldNotSatisfy` isInfixOf "doesn't typecheck"

    -- An @export that cannot be sent is a warning, so it does not stop the
    -- upload: jl4-service deploys the file's other exports and names the
    -- refused one, which the deploy prints.
    forM_ ["deploy", "redeploy"] \cmd ->
      it ("lets " <> cmd <> " of a file with an @export that cannot be sent past the local check") $ do
        let entry = fixtureDir </> "run-export-refused.l4"
        Output check _ _ <- runL4 bin ["check", entry]
        check `shouldBe` ExitSuccess
        Output code _ serr <- runL4 bin ([cmd, entry] ++ noServer)
        code `shouldBe` ExitFailure 1
        serr `shouldSatisfy` isInfixOf "Could not reach http://127.0.0.1:9"
        serr `shouldNotSatisfy` isInfixOf "doesn't typecheck"

    -- It uploads the file whatever the service, and reports what the service
    -- answers. 'withFakeService' stands in for jl4-service and counts the
    -- uploads.
    let refusedEntry = fixtureDir </> "deploy-export-refused.l4"
        server port = ["--server", "http://127.0.0.1:" <> show port]
    it "uploads a file with an @export that cannot be sent to a service that leaves it out, and prints what it left out" $
      withFakeService True False \port uploads -> do
        Output code sout serr <- runL4 bin (["deploy", refusedEntry] ++ server port)
        readIORef uploads `shouldReturn` 1
        code `shouldBe` ExitSuccess
        serr `shouldSatisfy` isInfixOf "These rules cannot be deployed (`l4 check` warns about them):"
        serr `shouldSatisfy` isInfixOf "`apply twice` cannot be deployed, because its input `f` is a function"
        serr `shouldNotSatisfy` isInfixOf "the rest of the file is uploaded"
        let out = filter (/= '\r') sout
        out `shouldSatisfy` isInfixOf "Deployed 'deploy-export-refused'"
        out `shouldSatisfy` isInfixOf "Left out 1 function that cannot be deployed"
        out `shouldSatisfy` isInfixOf "  apply twice (deploy-export-refused.l4)\n"
        out `shouldNotSatisfy` isInfixOf "is still served"
    -- Another file may export the same name, and the service serves that
    -- one; the refused entry says so ("nameServed"), and so does the output.
    it "says when the name of an @export it left out is still served, by an @export whose name matches it" $
      withFakeService True True \port _ -> do
        Output code sout _ <- runL4 bin (["deploy", refusedEntry] ++ server port)
        code `shouldBe` ExitSuccess
        filter (/= '\r') sout `shouldSatisfy` isInfixOf
          "  apply twice (deploy-export-refused.l4)\n    `apply twice` cannot be deployed, because its input `f` is a function.\n    `apply twice` is still served, by an @export whose name matches it.\n"
    it "says in --json when the name of an @export it left out is still served" $
      withFakeService True True \port _ -> do
        Output code json _ <- runL4 bin (["deploy", refusedEntry, "--json"] ++ server port)
        code `shouldBe` ExitSuccess
        json `shouldSatisfy` isInfixOf "{\"file\":\"deploy-export-refused.l4\",\"name\":\"apply twice\",\"nameServed\":true,"
    -- A service built before it left such an export out names none, so
    -- nothing is listed; what it did with the export is its own answer, as
    -- for any client (the fake applies the deploy).
    it "uploads a file with an @export that cannot be sent to a service that reports nothing left out, and lists nothing" $
      withFakeService False False \port uploads -> do
        Output code sout serr <- runL4 bin (["deploy", refusedEntry] ++ server port)
        readIORef uploads `shouldReturn` 1
        code `shouldBe` ExitSuccess
        serr `shouldSatisfy` isInfixOf "These rules cannot be deployed"
        filter (/= '\r') sout `shouldNotSatisfy` isInfixOf "Left out"
    it "still uploads a file with no refused @export, and says nothing of refused exports" $
      withFakeService False False \port uploads -> do
        Output code sout serr <- runL4 bin (["deploy", cleanImportEntry] ++ server port)
        readIORef uploads `shouldReturn` 1
        code `shouldBe` ExitSuccess
        filter (/= '\r') sout `shouldNotSatisfy` isInfixOf "Left out"
        serr `shouldNotSatisfy` isInfixOf "cannot be deployed"
        serr `shouldNotSatisfy` isInfixOf "the service decides what it leaves out"

  -- The names a multi-clause group is compiled to are spelled so that no
  -- source can write them ('L4.Parser.generatedName'), and say what they are.
  describe "multi-clause groups: the names they are compiled to" $ do
    let generatedSpellings = ["_pm_", "__pm_", "pm arg", "pm_fallthrough"]
        mentionsOldName out = any (`isInfixOf` out) generatedSpellings

    it "reads the clauses as one list of cases in l4 render" $ do
      Output code sout0 _ <- runL4 bin ["render", "--format", "text", multiClauseRenderFixture]
      code `shouldBe` ExitSuccess
      -- Windows ends lines with a carriage return, as in the l4 format test.
      let sout = filter (/= '\r') sout0
      sout `shouldSatisfy` ("| Green      | 2      |\n    | otherwise  | 3      |" `isInfixOf`)
      sout `shouldSatisfy` ("depends on input 1:" `isInfixOf`)
      sout `shouldSatisfy` ("(b) Otherwise: the result of clause 2." `isInfixOf`)
      sout `shouldSatisfy` ("The result of clause 2 depends on input 1:" `isInfixOf`)
      sout `shouldNotSatisfy` mentionsOldName

    it "names no generated input in the HTML rendering either" $ do
      Output code sout _ <- runL4 bin ["render", multiClauseRenderFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("input 1" `isInfixOf`)
      sout `shouldNotSatisfy` mentionsOldName

    it "names the later clauses by the clauses they hold in a trace" $ do
      Output code sout _ <- runL4 bin ["trace", multiClauseRenderFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("`the result of clauses 2 to 3`" `isInfixOf`)
      sout `shouldNotSatisfy` mentionsOldName

  -- `l4 batch` runs a module printed back as source. A multi-clause group
  -- prints as its clauses, from the AST ('L4.Print.writtenClauses'), so that
  -- no name the desugarer made up is written out as source, where a
  -- drafter's name could capture it, and nothing depends on the text around
  -- the clauses in the source (dittos, indentation).
  describe "l4 batch: re-prints a multi-clause group as its clauses" $ do
    let results args = do
          Output code sout _ <- runL4 bin (["batch"] <> args)
          code `shouldBe` ExitSuccess
          pure [ (objField row "status", outResult row)
               | l <- lines sout
               , Right row <- [eitherDecode (BSL8.pack l) :: Either String Value]
               ]
        outResult row = case objField row "output" of
          Just (Array os) | [o] <- foldr (:) [] os -> objField o "result"
          _ -> Nothing
        ok v = (Just (String "success"), Just v)
    it "reads a drafter's definition named like the binding of the later clauses" $
      results [batchClauses, "-e", "later", "--inputs", batchClausesColours]
        >>= (`shouldBe` map ok [Number 7, Number 2, Number 3])
    it "reads a drafter's definition named like the binding of the last clause" $
      results [batchClauses, "-e", "fee", "--inputs", batchClausesColours]
        >>= (`shouldBe` map ok [Number 1, Number 101, Number 3])
    it "reads a drafter's definition named like an input of a group with no GIVEN" $
      results [batchClauses, "-e", "through", "--inputs", batchClausesColours]
        >>= (`shouldBe` map ok [String "Blue", String "Red", String "Green"])
    it "reads a drafter's `input 1` in a group whose only clause left matches anything" $ do
      results [batchClausesCatchAll, "-e", "one", "--inputs", batchClausesColours]
        >>= (`shouldBe` map ok [String "Blue", String "Blue", String "Blue"])
      results [batchClausesCatchAll, "-e", "two", "--inputs", batchClausesColours]
        >>= (`shouldBe` map ok [String "Blue", String "Blue", String "Blue"])
    it "tests the input a pattern variable is named after, not the variable" $
      results [batchClausesCapture, "-e", "capture", "--inputs", batchClausesBooleans]
        >>= (`shouldBe` map ok [Number 1, Number 2, Number 1, Number 2])
    it "keeps what a ditto in a clause body copies" $
      results [batchClausesDitto, "--inputs", batchClausesColours]
        >>= (`shouldBe` map ok [Number 1, Number 0, Number 0])
    it "keeps what a ditto in a clause head copies" $
      results [batchClausesDittoHead, "--inputs", batchClausesB]
        >>= (`shouldBe` map ok [Number 1, Number 2])
    it "reads clauses indented with tabs" $
      results [batchClausesTabs, "--inputs", batchClausesColours]
        >>= (`shouldBe` map ok [Number 1, Number 3, Number 3])
    -- A string that spans lines keeps the later lines as the source wrote
    -- them: printed back as source, its line break is written as an escape
    -- (#595), so the printer's indentation cannot enter the string. `l4 run`
    -- gives "a\n      b".
    it "keeps a string that spans lines in a clause body" $ do
      results [batchClausesString, "--inputs", batchClausesColours]
        >>= (`shouldBe` map ok [String "a\n      b", String "z", String "z"])

  describe "l4 run on a definition whose evaluation raised" $ do
    -- A thunk whose evaluation raised is evaluated again on its next use, and
    -- raises again. It used to keep the mark of the aborted force, so its
    -- second use was reported as an infinite loop.
    it "raises the same error again on a second use" $ do
      Output _ sout _ <- runL4 bin ["run", fixtureDir </> "raise-twice.l4"]
      T.count "Division by zero" (T.pack sout) `shouldBe` 2
      sout `shouldNotSatisfy` ("Infinite loop" `isInfixOf`)

    -- The control: the check is still on. A definition that is its own operand,
    -- and a pair that are each other's, are infinite loops at every use.
    it "still reports a genuine loop as a loop, at every use" $ do
      Output _ sout _ <- runL4 bin ["run", fixtureDir </> "loop-twice.l4"]
      T.count "Infinite loop detected" (T.pack sout) `shouldBe` 4
      sout `shouldNotSatisfy` ("Division by zero" `isInfixOf`)

  describe "l4 run on an #ASSERT whose expression raises" $ do
    -- Typechecks cleanly; every @#ASSERT@ in it RAISES instead of deciding.
    let assertRaisesFixture = fixtureDir </> "assert-raises.l4"
        -- @#ASSERT P@ and @#ASSERT NOT P@ for a @P@ that raises, then one clean
        -- TRUE and one clean FALSE as controls.
        assertRaisesPairFixture = fixtureDir </> "assert-raises-pair.l4"
        -- Every @#ASSERT@ decides: one holds, one does not.
        assertCleanFixture = fixtureDir </> "assert-clean.l4"

    -- An #ASSERT whose expression RAISES is a distinct outcome from one that
    -- evaluates to FALSE. Before this was pinned, `#ASSERT P` and
    -- `#ASSERT NOT P` both reported "assertion failed" whenever P raised
    -- (division by zero, an assumed term, …), so a test suite could not tell
    -- a wrong answer from an error.
    it "reports an #ASSERT that raises as unevaluable, with the reason, never as failed" $ do
      Output _ sout _ <- runL4 bin ["run", assertRaisesFixture]
      sout `shouldSatisfy` ("assertion could not be evaluated" `isInfixOf`)
      sout `shouldSatisfy` ("Division by zero" `isInfixOf`)
      sout `shouldSatisfy` ("assumed term" `isInfixOf`)
      sout `shouldNotSatisfy` ("assertion failed" `isInfixOf`)

    -- It did not evaluate cleanly, so it is the crash that fails the run, as a
    -- #EVAL that raises does. A clean FALSE (below) stays exit 0.
    it "fails the run when an #ASSERT raises" $
      expectFail bin ["run", assertRaisesFixture]

    it "keeps kind \"assertion\", a null value and the reason in JSON when an #ASSERT raises" $ do
      env <- jsonEnvelope bin ["run", assertRaisesFixture, "--json"]
      objField env "ok" `shouldBe` Just (Bool False)
      case objField env "results" of
        Just (Array v) -> do
          length v `shouldBe` 2
          mapM_ (\r -> do
                   objField r "kind"  `shouldBe` Just (String "assertion")
                   objField r "value" `shouldBe` Just Null
                   case objField r "error" of
                     Just (String s) -> s `shouldSatisfy` ("assertion could not be evaluated" `T.isInfixOf`)
                     other -> expectationFailure ("Expected an error string, got " ++ show other))
                v
        other -> expectationFailure ("Expected results array, got " ++ show other)

    it "still typechecks the raising fixture — l4 check succeeds on it" $
      expectOk bin ["check", assertRaisesFixture] "Check succeeded."

    -- A bare assumed BOOLEAN is neither TRUE nor FALSE. `#ASSERT NOT b`
    -- forces b and raises; `#ASSERT b` (and `#ASSERT TRUE AND b`, which is just
    -- b) reduces to the symbolic b WITHOUT raising, and used to fall through to
    -- "assertion failed" -- so the polarities disagreed about the same
    -- undecidable term.
    it "reports an #ASSERT on a bare assumed BOOLEAN as undecided, in every spelling" $ do
      Output _ sout _ <- runL4 bin ["run", fixtureDir </> "assert-assumed.l4"]
      length (filter ("assertion could not be evaluated" `isInfixOf`) (lines sout)) `shouldBe` 3
      sout `shouldSatisfy` ("assumed term" `isInfixOf`)
      sout `shouldNotSatisfy` ("assertion failed" `isInfixOf`)
      sout `shouldNotSatisfy` ("assertion satisfied" `isInfixOf`)

    -- Alone, so that it cannot be the `NOT b` (which raises either way) that
    -- fails the run.
    it "fails the run when an #ASSERT is stuck on a bare assumed BOOLEAN" $
      expectFail bin ["run", fixtureDir </> "assert-assumed-bare.l4"]

    -- The second #ASSERT over a definition that raised must say what it raised.
    it "reports both polarities over one raising definition with what it raised" $ do
      Output _ sout _ <- runL4 bin ["run", fixtureDir </> "assert-twice.l4"]
      T.count "assertion could not be evaluated" (T.pack sout) `shouldBe` 2
      T.count "Division by zero" (T.pack sout) `shouldBe` 2
      sout `shouldNotSatisfy` ("assertion failed" `isInfixOf`)
      sout `shouldNotSatisfy` ("Infinite loop" `isInfixOf`)

    -- The control: a genuine loop is still a loop at every use.
    it "reports an #ASSERT over a genuine loop as a loop, at every use" $ do
      Output _ sout _ <- runL4 bin ["run", fixtureDir </> "assert-loop.l4"]
      T.count "assertion could not be evaluated" (T.pack sout) `shouldBe` 2
      T.count "Infinite loop detected" (T.pack sout) `shouldBe` 2
      sout `shouldNotSatisfy` ("assertion failed" `isInfixOf`)

    it "does not report P and NOT P as failed when P raises, and keeps the clean verdicts" $ do
      Output _ sout _ <- runL4 bin ["run", assertRaisesPairFixture]
      let out = T.pack sout
      T.count "assertion could not be evaluated" out `shouldBe` 2
      -- the one clean FALSE (boom 2) is the only "failed"
      T.count "assertion failed" out `shouldBe` 1
      T.count "assertion satisfied" out `shouldBe` 1

    it "gives P and NOT P a null value and a reason in JSON, and the controls true and false" $ do
      env <- jsonEnvelope bin ["run", assertRaisesPairFixture, "--json"]
      objField env "ok" `shouldBe` Just (Bool False)
      case objField env "results" of
        Just (Array v) -> do
          length v `shouldBe` 4
          case foldr (:) [] v of
            [p, notP, holds, fails] -> do
              mapM_ (\r -> do
                       objField r "value" `shouldBe` Just Null
                       case objField r "error" of
                         Just (String s) -> s `shouldSatisfy` ("assertion could not be evaluated" `T.isInfixOf`)
                         other -> expectationFailure ("Expected an error string, got " ++ show other))
                    [p, notP]
              objField holds "value" `shouldBe` Just (Bool True)
              objField holds "error" `shouldBe` Nothing
              objField fails "value" `shouldBe` Just (Bool False)
              objField fails "error" `shouldBe` Nothing
            other -> expectationFailure ("Expected four results, got " ++ show other)
        other -> expectationFailure ("Expected results array, got " ++ show other)

    -- The editor's squiggles come from these diagnostics. A raising #ASSERT is
    -- an Error that says why, and a satisfied one stays Information.
    it "publishes a raising #ASSERT as an Error diagnostic that says it could not be evaluated" $ do
      env <- jsonEnvelope bin ["run", assertRaisesPairFixture, "--json"]
      case objField env "diagnostics" of
        Just (Array ds) -> do
          let diag = T.intercalate "\n" [ s | String s <- foldr (:) [] ds ]
              -- the published diagnostic that starts at the given line, column 1
              at line = fst $ T.breakOn "File:" $
                T.drop 1 $ snd $ T.breakOn ("Range:    " <> line <> ":1-") diag
          at "7" `shouldSatisfy` ("DiagnosticSeverity_Error" `T.isInfixOf`)
          at "7" `shouldSatisfy` ("assertion could not be evaluated" `T.isInfixOf`)
          at "8" `shouldSatisfy` ("DiagnosticSeverity_Error" `T.isInfixOf`)
          at "8" `shouldSatisfy` ("assertion could not be evaluated" `T.isInfixOf`)
          at "9" `shouldSatisfy` ("DiagnosticSeverity_Information" `T.isInfixOf`)
          at "9" `shouldSatisfy` ("assertion satisfied" `T.isInfixOf`)
          at "10" `shouldSatisfy` ("assertion failed" `T.isInfixOf`)
        other -> expectationFailure ("Expected a diagnostics array, got " ++ show other)

    -- The other side of the line: a clean FALSE is a verdict, not a crash. It
    -- still fails the run, as a failed test (ruled by Meng 2026-09-29), but it
    -- is reported as failed, not as an assertion that could not be evaluated.
    it "fails the run on a clean FALSE #ASSERT, reported as failed" $ do
      Output code sout _ <- runL4 bin ["run", assertCleanFixture]
      code `shouldBe` ExitFailure 1
      sout `shouldSatisfy` ("assertion failed" `isInfixOf`)
      sout `shouldSatisfy` ("assertion satisfied" `isInfixOf`)
      sout `shouldNotSatisfy` ("could not be evaluated" `isInfixOf`)

  -- doc/test-docs.sh runs doc/check-l4-run-output.sh on what `l4 run` prints
  -- for each example under doc/, and fails an example for which it exits 1:
  -- one with a diagnostic of error severity, or with a refused #ASSERT, whose
  -- diagnostic is a warning. A refusing #EVAL passes, also when a later line
  -- of its reason starts as a refused #ASSERT's result does, or is that
  -- result's line exactly. It reads output whose lines end in CRLF as it reads
  -- output whose lines end in LF.
  describe "doc/check-l4-run-output.sh, on what l4 run prints" $ do
    let posixOnly act
          | Info.os == "mingw32" = pendingWith "needs a POSIX shell and awk"
          | otherwise = act
        checkRun fixture = do
          (code, _, _) <- readCreateProcessWithExitCode
            (proc "bash" ["-c", "\"$0\" run \"$1\" 2>&1 | bash \"$2\"", bin, fixtureDir </> fixture, checkRunOutputScript]) ""
          pure code
    it "passes a refusing #EVAL whose reason runs onto a line that starts \"assertion refused:\"" $ posixOnly $
      checkRun "refuse-multiline-reason.l4" `shouldReturn` ExitSuccess
    it "passes a refusing #EVAL whose reason has a line that holds only \"assertion refused:\"" $ posixOnly $
      checkRun "refuse-reason-line-assertion-refused.l4" `shouldReturn` ExitSuccess
    it "passes a refusing #EVAL beside a satisfied #ASSERT REFUSED" $ posixOnly $
      checkRun "refuse-eval.l4" `shouldReturn` ExitSuccess
    it "fails a refused #ASSERT" $ posixOnly $
      checkRun "refuse-assert.l4" `shouldReturn` ExitFailure 1
    it "fails a failed #ASSERT REFUSED, by its error diagnostic" $ posixOnly $
      checkRun "assert-refused-fails.l4" `shouldReturn` ExitFailure 1
    it "fails a refused #ASSERT when the lines end in CRLF" $ posixOnly $ do
      (code, _, _) <- readCreateProcessWithExitCode
        (proc "bash" [checkRunOutputScript])
        "Result:\r\n  assertion refused:\r\n  not modelled\r\n"
      code `shouldBe` ExitFailure 1

    -- doc/test-docs.sh runs this check, and no other, over what `l4 run`
    -- prints for each .l4 file under doc/ that it runs at exit 0: a refused
    -- #ASSERT there fails the docs, at that file, though `l4 run` exits 0
    -- for it, and a refusing #EVAL passes them, also when a line of its
    -- reason reads as a refused #ASSERT's result. A copy of the script and
    -- of the check, with one linked .l4 file beside them, is a doc/ of its
    -- own; this build's l4 is first on its PATH.
    let testDocsWith fixture = withSystemTempDirectory "l4-test-docs" \tmp -> do
          let doc = tmp </> "doc"
              binDir = tmp </> "bin"
          forM_ [doc </> "courses", doc </> "reference", binDir] (createDirectoryIfMissing True)
          forM_ ["test-docs.sh", "check-l4-run-output.sh"] \f ->
            copyFile (".." </> "doc" </> f) (doc </> f)
          copyFile (fixtureDir </> fixture) (doc </> "probe.l4")
          writeFile (doc </> "README.md") "[the probe](probe.l4)\n"
          createFileLink bin (binDir </> "l4")
          parent <- getEnvironment
          let path = binDir <> ":" <> fromMaybe "" (lookup "PATH" parent)
              inherited = filter ((/= "PATH") . fst) parent
          (code, out, err) <- readCreateProcessWithExitCode
            (proc "bash" [doc </> "test-docs.sh"]) {env = Just (("PATH", path) : inherited)} ""
          pure (code, out <> err)
    it "fails doc/test-docs.sh at a file under doc/ that holds a refused #ASSERT" $ posixOnly $ do
      (code, out) <- testDocsWith "refuse-assert.l4"
      (code, "Validation failed: probe.l4" `isInfixOf` out) `shouldBe` (ExitFailure 1, True)
    it "passes doc/test-docs.sh at a file under doc/ that holds a refusing #EVAL beside a satisfied #ASSERT REFUSED" $ posixOnly $ do
      (code, out) <- testDocsWith "refuse-eval.l4"
      (code, "Validation failed" `isInfixOf` out) `shouldBe` (ExitSuccess, False)
    forM_ [ ("runs onto a line that starts", "refuse-multiline-reason.l4")
          , ("has a line that holds only", "refuse-reason-line-assertion-refused.l4") ] \(how, fixture) ->
      it ("passes doc/test-docs.sh at a file under doc/ that holds a refusing #EVAL whose reason " <> how <> " \"assertion refused:\"") $ posixOnly $ do
        (code, out) <- testDocsWith fixture
        (code, "Validation failed" `isInfixOf` out) `shouldBe` (ExitSuccess, False)

  -- A directive that cannot be evaluated is not always the same failure. A
  -- CONSIDER with no matching branch, a division by zero and an #ASSERT whose
  -- expression raises are caught for that one directive: the run fails, but the
  -- other directives still print. A POST or FETCH that fails throws an HTTP
  -- exception that nothing catches there, so the whole file loses its results.
  -- doc/tutorials/getting-started/l4-cli/run.md and
  -- doc/reference/builtins/http-json.md say both. The same file used to exit 0
  -- and print "Checking succeeded." after a failed request.
  --
  -- The failing address is 127.0.0.1: it is an address, so nothing is looked
  -- up, and nothing is expected to listen on its https port. Nothing below
  -- depends on the operating system's wording of why the connection failed.
  describe "l4 run on a directive that cannot be evaluated" $ do
    forM_ [ ("POST", "request-post-fails.l4"), ("FETCH", "request-fetch-fails.l4") ] \(verb, file) -> do
      let fixture = fixtureDir </> file

      it ("fails the run and prints no result for any directive when a " <> verb <> " cannot connect") $ do
        Output code sout serr0 <- runL4 bin ["run", fixture]
        let serr = filter (/= '\r') serr0
        code `shouldBe` ExitFailure 1
        sout `shouldNotSatisfy` ("Evaluation[" `isInfixOf`)
        sout `shouldNotSatisfy` ("Result:" `isInfixOf`)
        sout `shouldNotSatisfy` ("Checking succeeded." `isInfixOf`)
        -- one message, which names the host and is against the first line of
        -- the file, not against the directive (line 6) that made the request
        T.count "VanillaHttpException" (T.pack serr) `shouldBe` 1
        serr `shouldSatisfy` ("\"127.0.0.1\"" `isInfixOf`)
        diagnosticAtLine 1 serr `shouldSatisfy` T.isInfixOf "DiagnosticSeverity_Error"
        diagnosticAtLine 1 serr `shouldSatisfy` T.isInfixOf "VanillaHttpException"
        diagnosticAtLine 6 serr `shouldBe` ""

      it ("reports ok=false, no results and one diagnostic in JSON when a " <> verb <> " cannot connect") $ do
        expectExit1 bin ["run", "--json", fixture]
        env <- jsonEnvelope bin ["run", "--json", fixture]
        objField env "ok" `shouldBe` Just (Bool False)
        objField env "results" `shouldBe` Just (Array mempty)
        case objField env "diagnostics" of
          Just (Array ds) -> do
            length ds `shouldBe` 1
            T.concat [ s | String s <- toList ds ] `shouldSatisfy` T.isInfixOf "VanillaHttpException"
          other -> expectationFailure ("Expected a diagnostics array, got " ++ show other)

      -- `l4 check` does not evaluate, so it makes no request.
      it ("does not make the " <> verb <> " under l4 check") $
        expectOk bin ["check", fixture] "Check succeeded."

    -- The control: take the request out and both results print.
    it "prints both results and exits 0 for the same file without the request" $ do
      Output code sout _ <- runL4 bin ["run", fixtureDir </> "request-none.l4"]
      code `shouldBe` ExitSuccess
      let out = filter (/= '\r') sout
      evalBlock 1 out `shouldSatisfy` T.isInfixOf "Result:\n  2\n"
      evalBlock 2 out `shouldSatisfy` T.isInfixOf "Result:\n  4\n"

    it "reports ok=true and both results in JSON for the same file without the request" $ do
      env <- jsonEnvelope bin ["run", "--json", fixtureDir </> "request-none.l4"]
      objField env "ok" `shouldBe` Just (Bool True)
      case objField env "results" of
        Just (Array v) -> length v `shouldBe` 2
        other          -> expectationFailure ("Expected a results array, got " ++ show other)

    -- These fail the run too, but only for the one directive.
    forM_ [ ("a CONSIDER with no matching branch", "eval-consider-mid.l4", 14, ["reached a CONSIDER that has no branch for it"])
          , ("a division by zero",                 "eval-div0-mid.l4",     5, ["Division by zero"])
          , ("an #ASSERT whose expression raises", "assert-raises-mid.l4", 5, ["assertion could not be evaluated", "Division by zero"])
          , ("a REPLACE of an empty text", "replace-nothing.l4", 2, ["REPLACE expects a text to look for, and was given an empty one"])
          , ("a SPLIT at an empty text", "split-at-nothing.l4", 2, ["SPLIT expects a text to split at, and was given an empty one"])
          ] \(what, file, midLine, messages) -> do
      let fixture = fixtureDir </> file

      it ("fails the run but keeps the other directives' results for " <> what) $
        expectMiddleLostInText bin fixture midLine messages

      it ("reports ok=false and all three results in JSON for " <> what) $
        expectMiddleLostInJson bin fixture messages

    -- An address that does not start with https:// is not a failed request: the
    -- evaluator reports it for that directive, and the others keep their results.
    forM_ [ ("POST", "request-post-http.l4"), ("FETCH", "request-fetch-http.l4") ] \(verb, file) -> do
      let fixture = fixtureDir </> file
          messages = ["Internal error", verb <> " only supports https"]

      it ("fails the run but keeps the other directives' results for a " <> verb <> " to an address that is not https") $
        expectMiddleLostInText bin fixture 6 messages

      it ("reports ok=false and all three results in JSON for a " <> verb <> " to an address that is not https") $
        expectMiddleLostInJson bin fixture messages

  -- A REFUSE that a directive reaches stops that directive, which reports the
  -- refusal and its reason. A refusal is an answer the program gives, not a
  -- failure of the run, so the run exits 0. A failed #ASSERT exits 1 (a test
  -- that fails fails the run), and so does an #ASSERT that RAISES; a refusal
  -- must not be conflated with either.
  describe "l4 run on a directive that refuses" $ do
    let refuseEvalFixture = fixtureDir </> "refuse-eval.l4"
        refuseAssertFixture = fixtureDir </> "refuse-assert.l4"
        refuseRunFixture = fixtureDir </> "refuse-run.l4"

    it "reports an #EVAL that refuses with its reason, and exits 0" $ do
      Output code sout _ <- runL4 bin ["run", refuseEvalFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("The model refuses to answer:" `isInfixOf`)
      sout `shouldSatisfy` ("not modelled" `isInfixOf`)
      sout `shouldNotSatisfy` ("evaluation exception" `isInfixOf`)

    it "reports an #ASSERT that refuses as refused in either polarity, with the refusal, and exits 0" $ do
      Output code sout _ <- runL4 bin ["run", refuseAssertFixture]
      code `shouldBe` ExitSuccess
      T.count "assertion refused:" (T.pack sout) `shouldBe` 2
      T.count "The model refuses to answer:" (T.pack sout) `shouldBe` 2
      sout `shouldNotSatisfy` ("assertion satisfied" `isInfixOf`)
      sout `shouldNotSatisfy` ("assertion failed" `isInfixOf`)
      sout `shouldNotSatisfy` ("could not be evaluated" `isInfixOf`)

    -- --json gives a refusing #EVAL its own kind, and a refused #ASSERT its
    -- reason under "refused" rather than "error". A consumer that reads every
    -- non-boolean assertion out of "error" would otherwise report a designed
    -- outcome as a defect.
    it "emits kind \"refused\" for a refusing #EVAL and a refused field for a refused #ASSERT" $ do
      env <- jsonEnvelope bin ["run", refuseRunFixture, "--json"]
      objField env "ok" `shouldBe` Just (Bool True)
      case objField env "results" of
        Just (Array v) -> case foldr (:) [] v of
          [ev, assertRefused, assertPlain] -> do
            objField ev "kind"   `shouldBe` Just (String "refused")
            objField ev "value"  `shouldBe` Just Null
            objField ev "reason" `shouldBe` Just (String "this case is not modelled")
            -- #ASSERT REFUSED holds: it is an ordinary satisfied assertion.
            objField assertRefused "kind"  `shouldBe` Just (String "assertion")
            objField assertRefused "value" `shouldBe` Just (Bool True)
            -- A PLAIN #ASSERT whose expression refuses is neither true nor
            -- false, and its reason is NOT under "error".
            objField assertPlain "kind"  `shouldBe` Just (String "assertion")
            objField assertPlain "value" `shouldBe` Just Null
            objField assertPlain "error" `shouldBe` Nothing
            case objField assertPlain "refused" of
              Just r  -> objField r "reason" `shouldBe` Just (String "this case is not modelled")
              other   -> expectationFailure ("Expected a refused object, got " ++ show other)
          other -> expectationFailure ("Expected 3 results, got " ++ show (length other))
        other -> expectationFailure ("Expected results array, got " ++ show other)

    -- The editor's squiggles come from these diagnostics. A refusal is a
    -- warning: not the error of a failed or a raising directive, and not the
    -- information of an answer. A satisfied #ASSERT REFUSED is information.
    it "publishes a refusing #EVAL and a refused #ASSERT as Warning diagnostics, and a satisfied #ASSERT REFUSED as Information" $ do
      env <- jsonEnvelope bin ["run", refuseRunFixture, "--json"]
      case objField env "diagnostics" of
        Just (Array ds) -> do
          let diag = T.intercalate "\n" [ s' | String s' <- foldr (:) [] ds ]
              -- the published diagnostic that starts at the given line, column 1
              at line = fst $ T.breakOn "File:" $
                T.drop 1 $ snd $ T.breakOn ("Range:    " <> line <> ":1-") diag
          at "7" `shouldSatisfy` ("DiagnosticSeverity_Warning" `T.isInfixOf`)
          at "7" `shouldSatisfy` ("The model refuses to answer:" `T.isInfixOf`)
          at "8" `shouldSatisfy` ("DiagnosticSeverity_Information" `T.isInfixOf`)
          at "8" `shouldSatisfy` ("assertion satisfied" `T.isInfixOf`)
          at "9" `shouldSatisfy` ("DiagnosticSeverity_Warning" `T.isInfixOf`)
          at "9" `shouldSatisfy` ("assertion refused:" `T.isInfixOf`)
        other -> expectationFailure ("Expected a diagnostics array, got " ++ show other)

    -- #ASSERT REFUSED has three ways to come out other than satisfied, and
    -- --json keeps them apart: an answer where a refusal was expected, and a
    -- refusal for a different reason, are both a false assertion that says
    -- why; an expression that raises is an assertion that could not be decided.
    it "reports a failed #ASSERT REFUSED as false with its reason, and a raising one as undecided" $ do
      env <- jsonEnvelope bin ["run", fixtureDir </> "assert-refused-outcomes.l4", "--json"]
      objField env "ok" `shouldBe` Just (Bool False)
      case objField env "results" of
        Just (Array v) -> case foldr (:) [] v of
          [answered, wrongReason, raised] -> do
            objField answered "kind"  `shouldBe` Just (String "assertion")
            objField answered "value" `shouldBe` Just (Bool False)
            objField answered "error" `shouldBe`
              Just (String "assertion failed: expected a refusal, but the expression produced a value")
            objField wrongReason "kind"  `shouldBe` Just (String "assertion")
            objField wrongReason "value" `shouldBe` Just (Bool False)
            objField wrongReason "error" `shouldBe`
              Just (String "assertion failed: expected the refusal \"some other reason\", got \"this case is not modelled\"")
            objField raised "kind"  `shouldBe` Just (String "assertion")
            objField raised "value" `shouldBe` Just Null
            case objField raised "error" of
              Just (String t) -> t `shouldSatisfy` T.isPrefixOf "assertion could not be evaluated:"
              other           -> expectationFailure ("Expected an error text, got " ++ show other)
          other -> expectationFailure ("Expected 3 results, got " ++ show (length other))
        other -> expectationFailure ("Expected results array, got " ++ show other)

    -- The editor's squiggles come from these diagnostics: a failed #ASSERT
    -- REFUSED is an Error that says what failed, as a clean FALSE #ASSERT is.
    it "publishes a failed #ASSERT REFUSED as an Error diagnostic that says why" $ do
      env <- jsonEnvelope bin ["run", fixtureDir </> "assert-refused-fails.l4", "--json"]
      case objField env "diagnostics" of
        Just (Array ds) -> do
          let diag = T.intercalate "\n" [ s | String s <- foldr (:) [] ds ]
              -- the published diagnostic that starts at the given line, column 1
              at line = fst $ T.breakOn "File:" $
                T.drop 1 $ snd $ T.breakOn ("Range:    " <> line <> ":1-") diag
          at "8" `shouldSatisfy` ("DiagnosticSeverity_Error" `T.isInfixOf`)
          at "8" `shouldSatisfy` ("expected a refusal, but the expression produced a value" `T.isInfixOf`)
          at "9" `shouldSatisfy` ("DiagnosticSeverity_Error" `T.isInfixOf`)
          at "9" `shouldSatisfy` ("expected the refusal \"some other reason\"" `T.isInfixOf`)
        other -> expectationFailure ("Expected a diagnostics array, got " ++ show other)

    -- A failed #ASSERT REFUSED is a verdict, as a clean FALSE #ASSERT is, and
    -- fails the run as one does (ruled by Meng 2026-09-29).
    it "fails the run on a failed #ASSERT REFUSED, with what failed and why" $ do
      Output code sout _ <- runL4 bin ["run", fixtureDir </> "assert-refused-fails.l4"]
      code `shouldBe` ExitFailure 1
      sout `shouldSatisfy` ("assertion failed: expected a refusal, but the expression produced a value" `isInfixOf`)
      sout `shouldSatisfy`
        ("assertion failed: expected the refusal \"some other reason\", got \"this case is not modelled\"" `isInfixOf`)
      sout `shouldNotSatisfy` ("could not be evaluated" `isInfixOf`)

  -- A refusing batch row has status "refused" and carries the reason under
  -- its result. Unlike an erroring row it does NOT stop the batch (the row
  -- after it is still processed, with no -c) and does not make the command
  -- fail.
  describe "l4 batch on a row that refuses" $ do
    it "gives a refusing batch row the status refused, its reason under its result, and still processes the next row" $ do
      Output code sout _ <-
        runL4 bin ["batch", fixtureDir </> "refuse-batch.l4", "--inputs", fixtureDir </> "refuse-batch.json"]
      code `shouldBe` ExitSuccess
      case filter (not . null) (lines sout) of
        [refusedRow, answeredRow] -> do
          refusedRow `shouldSatisfy` ("\"status\":\"refused\"" `isInfixOf`)
          refusedRow `shouldSatisfy`
            ("\"refused\":{\"reason\":\"this schedule is not encoded for years before 2000\"}" `isInfixOf`)
          -- the reason is also in the diagnostics, as an erroring row's message is
          refusedRow `shouldSatisfy`
            ("\"diagnostics\":[\"The model refuses to answer:\"" `isInfixOf`)
          answeredRow `shouldSatisfy` ("\"diagnostics\":[]" `isInfixOf`)
          answeredRow `shouldSatisfy` ("\"status\":\"success\"" `isInfixOf`)
          answeredRow `shouldSatisfy` ("\"result\":100" `isInfixOf`)
          -- the module's #ASSERT REFUSED directives are not run with a row
          forM_ [refusedRow, answeredRow] $ \row ->
            case eitherDecode (BSL8.pack row) :: Either String Value of
              Right v | Just (Array outs) <- objField v "output" -> length outs `shouldBe` 1
              other -> expectationFailure ("Expected a row with a list of outputs, got " ++ show other)
        other -> expectationFailure ("Expected 2 rows, got " ++ show (length other))

    -- The prelude's TBD is a REFUSE: a rule that reads it, itself or through a
    -- helper, answers a row that does not reach it, and refuses a row that does,
    -- with the prelude's reason.
    it "answers a row that avoids the prelude's TBD, and refuses one that reaches it, in the rule's own body or through a helper" $
      withSystemTempDirectory "l4-batch-tbd" \dir -> do
        let file = dir </> "tbd.l4"
            rows = dir </> "rows.json"
            reason = "\"refused\":{\"reason\":\"TBD: this rule has not been written yet\"}"
        writeFile file $ unlines
          [ "IMPORT prelude"
          , ""
          , "GIVEN n IS A NUMBER"
          , "GIVETH A NUMBER"
          , "`pending` n MEANS IF n > 0 THEN n ELSE TBD"
          , ""
          , "@export Draft"
          , "GIVEN n IS A NUMBER"
          , "GIVETH A NUMBER"
          , "`draft` n MEANS IF n > 0 THEN n ELSE TBD"
          , ""
          , "@export Draft through a helper"
          , "GIVEN n IS A NUMBER"
          , "GIVETH A NUMBER"
          , "`draft via` n MEANS `pending` n"
          ]
        writeFile rows "[{\"n\":5},{\"n\":0}]"
        forM_ ["draft", "draft via"] \entry -> do
          Output code sout _ <- runL4 bin ["batch", file, "-e", entry, "--inputs", rows]
          code `shouldBe` ExitSuccess
          case filter (not . null) (lines sout) of
            [answeredRow, refusedRow] -> do
              answeredRow `shouldSatisfy` ("\"status\":\"success\"" `isInfixOf`)
              answeredRow `shouldSatisfy` ("\"result\":5" `isInfixOf`)
              refusedRow `shouldSatisfy` ("\"status\":\"refused\"" `isInfixOf`)
              refusedRow `shouldSatisfy` (reason `isInfixOf`)
            other -> expectationFailure ("Expected 2 rows for " ++ entry ++ ", got " ++ show (length other))

  -- The REPL says a refusal is one, with its reason, where it would say
  -- "Error:" for an evaluation that raised: for an expression, for the same
  -- expression traced, and for an #ASSERT. Its fixture carries an
  -- #ASSERT REFUSED, which the REPL removes before it answers, so each exact
  -- reply below is the query's alone.
  describe "the REPL on an expression that refuses" $ do
    mRepl <- runIO $ do
      fromEnv <- lookupEnv "L4_REPL_BIN"
      case fromEnv of
        Just p  -> do ok <- doesFileExist p
                      pure (if ok then Just p else Nothing)
        Nothing -> do
          (code, out, _) <- readCreateProcessWithExitCode (proc "cabal" ["list-bin", "exe:jl4-repl"]) ""
          let path = takeWhile (`notElem` ("\r\n" :: String)) out
          ok <- doesFileExist path
          pure (if code == ExitSuccess && ok then Just path else Nothing)
    let refuseFile = fixtureDir </> "refuse-eval.l4"
        -- one reply per query, loading the file first, in a directory of its own
        -- because the REPL keeps a history file in the one it is in
        replReplies repl queries = withSystemTempDirectory "l4-repl-refuse" \work ->
          replRepliesIn work repl queries
        replRepliesIn work repl queries = do
          absFile <- makeAbsolute refuseFile
          (Just hin, Just hout, Just herr, ph) <- createProcess (proc repl [absFile])
            { std_in = CreatePipe, std_out = CreatePipe, std_err = CreatePipe, cwd = Just work }
          BS.hPut hin (TE.encodeUtf8 (T.pack (unlines (queries <> [":quit"]))))
          hClose hin
          hSetBinaryMode hout True
          hSetBinaryMode herr True
          soutBytes <- BS.hGetContents hout
          _ <- BS.hGetContents herr
          _ <- waitForProcess ph
          let out = T.pack (filter (/= '\r') (T.unpack (TE.decodeUtf8Lenient soutBytes)))
          pure (map T.strip (take (length queries) (drop 1 (T.splitOn "jl4> " out))))
        withRepl act = case mRepl of
          Nothing   -> pendingWith "jl4-repl was not found: set L4_REPL_BIN, or build it with `cabal build jl4-repl`"
          Just repl -> act repl

    it "answers Refused: and the reason, for an expression and an #ASSERT, plain and traced" $ withRepl \repl -> do
      replies <- replReplies repl
        [ "`not modelled` PLUS 1"
        , ":traceascii `not modelled` PLUS 1"
        , "#ASSERT `not modelled` EQUALS 1"
        , ":traceascii #ASSERT `not modelled` EQUALS 1"
        ]
      case replies of
        [plain, traced, asserted, tracedAsserted] -> do
          plain `shouldBe` "Refused: not modelled"
          traced `shouldSatisfy` T.isPrefixOf "Refused: not modelled\n"
          asserted `shouldBe` "Refused: not modelled"
          tracedAsserted `shouldSatisfy` T.isPrefixOf "Refused: not modelled\n"
          forM_ replies $ \reply -> reply `shouldNotSatisfy` T.isInfixOf "Error"
        other -> expectationFailure ("Expected 4 replies, got " ++ show other)

    -- A reason that runs over several lines stands each later line under its
    -- first, for an expression and an #ASSERT, plain and traced.
    it "stands every line of a reason over several lines under the first" $ withRepl \repl -> do
      let refusal = "REFUSE \"line one\\nline two\"" :: String
      replies <- replReplies repl
        [ refusal
        , ":traceascii " <> refusal
        , "#ASSERT " <> refusal
        , ":traceascii #ASSERT " <> refusal
        ]
      -- the first two lines of each reply; :traceascii adds the trace below them
      map (take 2 . T.lines) replies `shouldBe`
        replicate 4 ["Refused: line one", "         line two"]

    -- A reason outside ASCII comes back as it went in, through a pipe each
    -- way: UTF-8, which on Windows is not the console's code page.
    it "reads a query and writes its reply in UTF-8" $ withRepl \repl -> do
      replies <- replReplies repl ["REFUSE \"§ 12 is not modelled\""]
      replies `shouldBe` ["Refused: § 12 is not modelled"]

    it "lists #ASSERT REFUSED in its :help" $ withRepl \repl -> do
      replies <- replReplies repl [":help"]
      map (T.isInfixOf "#ASSERT REFUSED <expr> [BECAUSE \"reason\"]") replies `shouldBe` [True]

    -- A failed #ASSERT REFUSED is a false assertion that says why, plain and
    -- under :traceascii, for an answer and for a refusal with another reason.
    it "answers False and says why, for a failed #ASSERT REFUSED" $ withRepl \repl -> do
      replies <- replReplies repl
        [ "#ASSERT REFUSED 1"
        , ":traceascii #ASSERT REFUSED 1"
        , "#ASSERT REFUSED `not modelled` BECAUSE \"some other reason\""
        ]
      -- the first line of each reply; :traceascii adds the trace below it
      map (T.takeWhile (/= '\n')) replies `shouldBe`
        [ "False (assertion failed: expected a refusal, but the expression produced a value)"
        , "Result: False (assertion failed: expected a refusal, but the expression produced a value)"
        , "False (assertion failed: expected the refusal \"some other reason\", got \"not modelled\")"
        ]

    -- The root of a trace carries the directive's outcome, so a refusal met
    -- only while the answer is read in full, below its head, is at the root,
    -- in the text trace and in the graph, for an expression and for an
    -- #ASSERT REFUSED that it satisfies.
    it "puts a refusal met below the answer's head at the root of the trace" $ withRepl \repl -> do
      replies <- replReplies repl
        [ ":traceascii JUST `not modelled`"
        , ":trace JUST `not modelled`"
        , ":traceascii #ASSERT REFUSED JUST `not modelled`"
        ]
      case replies of
        [ascii, dot, asserted] -> do
          ascii `shouldSatisfy` T.isPrefixOf "Refused: not modelled\n"
          last (T.lines ascii) `shouldSatisfy` T.isSuffixOf "↯ refused: not modelled"
          asserted `shouldSatisfy` T.isPrefixOf "Result: True (assertion passed)\n"
          last (T.lines asserted) `shouldSatisfy` T.isSuffixOf "↯ refused: not modelled"
          let root = fst (T.breakOn "style=filled" (snd (T.breakOn "0 [label=" dot)))
          root `shouldSatisfy` T.isInfixOf "↯ refused: not modelled"
          root `shouldSatisfy` T.isInfixOf "#ffcccc"
        other -> expectationFailure ("Expected 3 replies, got " ++ show other)

    -- A trace saved with :tracefile names its result in its header: a
    -- refusal as one, not as an error, for an expression and for an #ASSERT,
    -- and a failed #ASSERT REFUSED as a false assertion that says why.
    it "names a refusal as one in the header of a trace saved with :tracefile" $ withRepl \repl ->
      withSystemTempDirectory "l4-repl-refuse" \work -> do
        replies <- replRepliesIn work repl
          [ ":tracefile " <> (work </> "trace")
          , ":trace `not modelled` PLUS 1"
          , ":trace #ASSERT `not modelled` EQUALS 1"
          , ":trace #ASSERT REFUSED 1"
          ]
        length replies `shouldBe` 4
        -- the trace is saved with the platform's line endings, as `l4 trace` saves one
        headers <- forM ["trace-01.dot", "trace-02.dot", "trace-03.dot"] \name -> do
          saved <- T.filter (/= '\r') . TE.decodeUtf8Lenient <$> BS.readFile (work </> name)
          pure [ l | l <- T.lines saved, "// Result: " `T.isPrefixOf` l ]
        case headers of
          [[expr], [asserted], [failed]] -> do
            forM_ [expr, asserted] \resultLine -> do
              resultLine `shouldSatisfy` T.isPrefixOf "// Result: Refused"
              resultLine `shouldSatisfy` T.isInfixOf "not modelled"
              resultLine `shouldNotSatisfy` T.isInfixOf "Error"
            failed `shouldBe`
              "// Result: False (assertion failed: expected a refusal, but the expression produced a value)"
          other -> expectationFailure ("Expected one Result line in each of three traces, got " ++ show other)

  -- The REPL's :type names the inference variables of a polymorphic type `a`,
  -- `b`, ... by order of first appearance, as #CHECK does, and not by the
  -- checker's internal labels (`x5`), which change whenever the file does.
  describe "the REPL's :type" $ do
    mRepl <- runIO locateReplBinary
    let withRepl act = maybe (pendingWith "jl4-repl was not found: set L4_REPL_BIN, or build it with `cabal build jl4-repl`") act mRepl
        replies repl file queries = withSystemTempDirectory "l4-repl-type" \work ->
          replRepliesFor work repl (fixtureDir </> file) queries

    it "names inference variables a, b, ... and not by the checker's labels" $ withRepl \repl -> do
      rs <- replies repl "repl-type.l4"
        [ ":type GIVEN x, y YIELD x"
        , ":t GIVEN x YIELD granted"
        ]
      rs `shouldBe`
        [ "FUNCTION FROM a AND b TO a"
        , "FUNCTION FROM a TO decision"
        ]

    -- Naming the input `a` too would print the text of the identity function.
    it "skips a name that is a type in the printed type" $ withRepl \repl -> do
      rs <- replies repl "repl-type-collision.l4" [":type GIVEN `the application` YIELD approved"]
      rs `shouldBe` ["FUNCTION FROM b TO a"]

  -- What an IMPORT under a § heading brings in is in scope in that section
  -- only. A line typed at the prompt can still use it, as it can use every
  -- rule of the file.
  describe "the REPL with a file that has an IMPORT under a heading" $ do
    mRepl <- runIO locateReplBinary
    let withRepl act = maybe (pendingWith "jl4-repl was not found: set L4_REPL_BIN, or build it with `cabal build jl4-repl`") act mRepl
        replies repl queries = withSystemTempDirectory "l4-repl-section-import" \work -> do
          writeFile (work </> "shapes.l4") (unlines
            [ "DECLARE Shape HAS", "  sides IS A NUMBER"
            , "GIVEN n IS A NUMBER", "GIVETH A NUMBER", "`twice` n MEANS n TIMES 2" ])
          writeFile (work </> "main.l4") (unlines
            [ "§ `Shapes`", "IMPORT shapes"
            , "GIVEN shape IS A Shape", "GIVETH A NUMBER", "`corners` shape MEANS shape's sides"
            , "§ `Counting`"
            , "GIVEN n IS A NUMBER", "GIVETH A NUMBER", "`thrice` n MEANS n TIMES 3" ])
          replRepliesFor work repl (work </> "main.l4") queries

    it "runs the rules of every section, and what the headings' IMPORTs bring in" $ withRepl \repl -> do
      rs <- replies repl ["`thrice` 2", "`corners` (Shape WITH sides IS 4)", "`twice` 5", ":type `twice`"]
      rs `shouldBe` ["6", "4", "10", "FUNCTION FROM NUMBER TO NUMBER"]

    it "lists what they bring in, and refuses a name that nothing has" $ withRepl \repl -> do
      rs <- replies repl [":info twice", "`fourfold` 5"]
      case rs of
        [info, unknown] -> do
          info `shouldSatisfy` ("FUNCTION FROM NUMBER TO NUMBER" `T.isInfixOf`)
          unknown `shouldBe` "Failed to type check expression"
        other -> expectationFailure ("Expected 2 replies, got " ++ show other)

  -- The REPL's :info and :env print an inferred polymorphic type as #CHECK
  -- does, with `a`, `b`, ..., and not with the checker's internal labels (`z5`).
  describe "the REPL's :info and :env" $ do
    mRepl <- runIO locateReplBinary
    let infoFile = fixtureDir </> "repl-info.l4"
        withRepl act = maybe (pendingWith "jl4-repl was not found: set L4_REPL_BIN, or build it with `cabal build jl4-repl`") act mRepl

    it "names the type variables in :info and :env a, b, ..." $ withRepl \repl ->
      withSystemTempDirectory "l4-repl-info" \work -> do
        rs <- replRepliesFor work repl infoFile [":info pick", ":info same", ":env"]
        case rs of
          [pick, same, env] -> do
            T.takeWhile (/= '\n') pick `shouldBe` "pick :: FUNCTION FROM a TO a"
            T.takeWhile (/= '\n') same `shouldBe` "same :: FUNCTION FROM NUMBER TO FUNCTION FROM a TO a"
            filter (\l -> any (`T.isPrefixOf` l) ["pick: ", "same: "]) (T.lines env) `shouldBe`
              [ "pick: FUNCTION FROM a TO a"
              , "same: FUNCTION FROM NUMBER TO FUNCTION FROM a TO a"
              ]
          other -> expectationFailure ("Expected 3 replies, got " ++ show other)

  -- A rule that may refuse to answer gets no query plan, from the REPL or from
  -- the language server: each says why in the one sentence core gives, which
  -- names the rule and every reason it may refuse with, read from the rule and
  -- from the definitions it calls, in a file it imports or in its own. A rule
  -- beside it is planned. The REPL declines a rule over a number that may
  -- refuse, where the ladder would draw nothing. The language server answers
  -- l4/queryPlan for the rule whose decision graph it drew last, and decides
  -- the decline when it draws the graph.
  describe "the query planners on a rule that may refuse" $ do
    mRepl <- runIO locateReplBinary
    let mainFile = queryPlanDeclineDir </> "main.l4"
        coveredDeclined :: T.Text
        coveredDeclined = "No query plan for covered: it may refuse to answer, with the reason \"insurance is not modelled\"."
        checkedDeclined :: T.Text
        checkedDeclined = "No query plan for checked: it may refuse to answer, with the reason \"insurance is not modelled\" or \"minors are not modelled\"."
        settledDeclined :: T.Text
        settledDeclined = "No query plan for settled: it may refuse to answer, with the reason \"residence is not modelled\"."
        withRepl act = maybe (pendingWith "jl4-repl was not found: set L4_REPL_BIN, or build it with `cabal build jl4-repl`") act mRepl
        -- Draw a rule's decision graph in the language server, from its lens,
        -- the last one at or above the line that names it, and give back the
        -- version of the document the graph is drawn from.
        drawRule :: (T.Text -> Value -> IO (Maybe Value)) -> T.Text -> T.Text -> T.Text -> IO (Maybe Value)
        drawRule request uri source name = drawRuleAt request uri source name 0
        -- The same, for the rule on the nth line, from 0, that names it.
        drawRuleAt :: (T.Text -> Value -> IO (Maybe Value)) -> T.Text -> T.Text -> T.Text -> Int -> IO (Maybe Value)
        drawRuleAt request uri source name nth =
          lensArgsAt request uri source name nth >>= \case
            Just args@(verDocId : _) -> do
              drawn <- request "workspace/executeCommand"
                (Aeson.object ["command" Aeson..= ("l4.visualize" :: T.Text), "arguments" Aeson..= args])
              (drawn >>= (`objField` "result")) `shouldSatisfy` maybe False (/= Null)
              pure (Just verDocId)
            _ -> pure Nothing
        -- The arguments of the decision graph lens of the rule on the nth
        -- line, from 0, that names it: the last lens at or above that line.
        lensArgsAt :: (T.Text -> Value -> IO (Maybe Value)) -> T.Text -> T.Text -> T.Text -> Int -> IO (Maybe [Value])
        lensArgsAt request uri source name nth = do
          lenses <- request "textDocument/codeLens" (Aeson.object ["textDocument" Aeson..= Aeson.object ["uri" Aeson..= uri]])
          let graphLenses =
                [ (line, args)
                | Just (Array ls) <- [lenses >>= (`objField` "result")]
                , lens <- toList ls
                , Just (String "Decision graph") <- [lens `objField` "command" >>= (`objField` "title")]
                , Just (Number line) <- [lens `objField` "range" >>= (`objField` "start") >>= (`objField` "line")]
                , Just (Array args) <- [lens `objField` "command" >>= (`objField` "arguments")]
                ]
              decideLines = [i | (i, l) <- zip [0 :: Int ..] (T.lines source), ("DECIDE " <> name <> " ") `T.isPrefixOf` l]
              decideLine = case drop nth decideLines of
                l : _ -> l
                [] -> length (T.lines source)
          case reverse [args | (line, args) <- graphLenses, line <= fromIntegral decideLine] of
            args : _ | not (null args) -> pure (Just (toList args))
            _ -> do
              expectationFailure ("no decision graph lens for " <> T.unpack name <> " in " <> show lenses)
              pure Nothing
        -- Ask the language server for the plan of a rule, with an answer for
        -- each input given and no other, giving the version of the document
        -- its graph is drawn from: the result, or the error.
        askPlanWith :: (T.Text -> Value -> IO (Maybe Value)) -> T.Text -> [(T.Text, Bool)] -> Value -> IO (Maybe Value)
        askPlanWith request name bindings verDocId = do
          answer <- request "l4/queryPlan" (Aeson.object
            [ "fnName" Aeson..= name
            , "bindings" Aeson..= Aeson.object [Key.fromText input Aeson..= known | (input, known) <- bindings]
            , "verDocId" Aeson..= verDocId
            ])
          pure (answer >>= \a -> a `objField` "result" <|> a `objField` "error")
        -- The same, with no input known.
        askPlan :: (T.Text -> Value -> IO (Maybe Value)) -> T.Text -> Value -> IO (Maybe Value)
        askPlan request name = askPlanWith request name []
        -- The language server with the fixture open, and a way to ask it for
        -- the plan of a rule: draw the rule's decision graph, then ask
        -- l4/queryPlan with an answer for each input given.
        withLspPlanner :: ((T.Text -> [(T.Text, Bool)] -> IO (Maybe Value)) -> IO ()) -> IO ()
        withLspPlanner act = do
          source <- TE.decodeUtf8 <$> BS.readFile mainFile
          withOpenDocument bin mainFile \uri _notify request ->
            act \name bindings -> drawRule request uri source name >>= maybe (pure Nothing) (askPlanWith request name bindings)
        -- The language server with a file of the given text open, in a
        -- directory of its own.
        withRuleFile :: T.Text -> (T.Text -> (T.Text -> Value -> IO ()) -> (T.Text -> Value -> IO (Maybe Value)) -> IO ()) -> IO ()
        withRuleFile source act =
          withSystemTempDirectory "l4-lsp-queryplan" \scratch -> do
            work <- canonicalizePath scratch
            let file = work </> "rule.l4"
            BS.writeFile file (TE.encodeUtf8 source)
            withOpenDocument bin file act
        -- Draw a decision graph with the given arguments of l4.visualize.
        visualize :: (T.Text -> Value -> IO (Maybe Value)) -> [Value] -> IO (Maybe Value)
        visualize request args = request "workspace/executeCommand"
          (Aeson.object ["command" Aeson..= ("l4.visualize" :: T.Text), "arguments" Aeson..= args])
        -- The label of every atom of every input a plan asks for, in its
        -- order.
        asksOf :: Maybe Value -> [T.Text]
        asksOf plan =
          [ label
          | Just (Array asks) <- [plan >>= (`objField` "asks")]
          , ask <- toList asks
          , Just (Array atoms) <- [ask `objField` "atoms"]
          , atom <- toList atoms
          , Just (String label) <- [atom `objField` "label"]
          ]
        -- The unique of every node of a drawn graph that names the
        -- definition and can be inlined.
        inlinableUniques :: T.Text -> Value -> [Value]
        inlinableUniques label = \case
          Object o ->
            [ u
            | KeyMap.lookup "canInline" o == Just (Bool True)
            , Just n <- [KeyMap.lookup "name" o]
            , n `objField` "label" == Just (String label)
            , Just u <- [n `objField` "unique"]
            ]
              <> concatMap (inlinableUniques label) (KeyMap.elems o)
          Array a -> concatMap (inlinableUniques label) (toList a)
          _ -> []
        declinedWith :: T.Text -> T.Text -> [T.Text] -> Value
        declinedWith rule sentence reasons = Aeson.object
          [ "error" Aeson..= sentence
          , "kind" Aeson..= ("declined" :: T.Text)
          , "rule" Aeson..= rule
          , "reasons" Aeson..= reasons
          ]
        didChange :: (T.Text -> Value -> IO ()) -> T.Text -> Int -> T.Text -> IO ()
        didChange notify uri version text = notify "textDocument/didChange" (Aeson.object
          [ "textDocument" Aeson..= Aeson.object ["uri" Aeson..= uri, "version" Aeson..= version]
          , "contentChanges" Aeson..= [Aeson.object ["text" Aeson..= text]]
          ])

    it "the REPL's :queryplan says why it declines, with an answer for an input or without, and plans a rule beside it" $ withRepl \repl -> do
      replies <- withSystemTempDirectory "l4-repl-queryplan" \work ->
        replRepliesFor work repl mainFile
          [ ":queryplan covered"
          , ":queryplan covered adult=false"
          , ":queryplan checked"
          , ":queryplan planned"
          , ":queryplan planned adult=false"
          ]
      case replies of
        [covered, coveredAnswered, checked, planned, plannedAnswered] -> do
          covered `shouldBe` coveredDeclined
          coveredAnswered `shouldBe` coveredDeclined
          checked `shouldBe` checkedDeclined
          planned `shouldSatisfy` T.isPrefixOf "determined: Unknown\n"
          plannedAnswered `shouldSatisfy` T.isPrefixOf "determined: False\n"
        other -> expectationFailure ("Expected 5 replies, got " ++ show other)

    it "the REPL's :queryplan declines a rule that refuses through a definition in its own file" $ withRepl \repl -> do
      replies <- withSystemTempDirectory "l4-repl-queryplan" \work ->
        replRepliesFor work repl mainFile [":queryplan settled"]
      replies `shouldBe` [settledDeclined]

    it "the REPL's :queryplan declines a rule over a number that may refuse, where the ladder would draw nothing" $ withRepl \repl -> do
      replies <- withSystemTempDirectory "l4-repl-queryplan" \work ->
        replRepliesFor work repl mainFile [":queryplan fee", ":queryplan charge"]
      replies `shouldBe`
        [ "No query plan for fee: it may refuse to answer, with the reason \"a negative fee is not modelled\"."
        , "Can only visualize, as a ladder diagram, a DECIDE that returns a boolean."
        ]

    it "the language server's l4/queryPlan declines a rule whose REFUSE is its own, on every path, with an answer for an input or without" $ do
      let source = T.unlines
            [ "GIVEN resident IS A BOOLEAN"
            , "GIVETH A BOOLEAN"
            , "DECIDE target IF IF resident THEN REFUSE \"one\" ELSE REFUSE \"two\""
            ]
          declined = Just (declinedWith "target"
            "No query plan for target: it may refuse to answer, with the reason \"one\" or \"two\"."
            ["one", "two"])
      withRuleFile source \uri _notify request -> do
        drawnAt <- drawRule request uri source "target"
        let planWith bindings = maybe (pure Nothing) (askPlanWith request "target" bindings) drawnAt
        planWith [] >>= (`shouldBe` declined)
        planWith [("resident", True)] >>= (`shouldBe` declined)
        planWith [("resident", False)] >>= (`shouldBe` declined)

    it "the language server's l4/queryPlan declines a rule that refuses through a definition it imports" $
      withLspPlanner \planOf -> do
        planOf "covered" [] >>= (`shouldBe` Just (declinedWith "covered" coveredDeclined ["insurance is not modelled"]))
        planOf "checked" [] >>= (`shouldBe` Just (declinedWith "checked" checkedDeclined ["insurance is not modelled", "minors are not modelled"]))

    it "the language server's l4/queryPlan declines a rule that refuses through a definition it imports, once the graph is drawn again on a change to the document" $ do
      source <- TE.decodeUtf8 <$> BS.readFile mainFile
      withOpenDocument bin mainFile \uri notify request -> do
        _ <- drawRule request uri source "covered"
        didChange notify uri 2 (source <> "\n")
        redrawn <- visualize request [Aeson.object ["uri" Aeson..= uri, "version" Aeson..= (2 :: Int)]]
        let redrawnAt = redrawn >>= (`objField` "result") >>= (`objField` "verDocId")
        (redrawnAt >>= (`objField` "version")) `shouldBe` Just (Number 2)
        maybe (pure Nothing) (askPlan request "covered") redrawnAt
          >>= (`shouldBe` Just (declinedWith "covered" coveredDeclined ["insurance is not modelled"]))

    it "the language server's l4/queryPlan declines a rule that refuses through a definition in its own file" $
      withLspPlanner \planOf ->
        planOf "settled" [] >>= (`shouldBe` Just (declinedWith "settled" settledDeclined ["residence is not modelled"]))

    it "the language server's l4/queryPlan plans a rule that cannot refuse, with an answer for an input or without" $
      withLspPlanner \planOf -> do
        planned <- planOf "planned" []
        (planned >>= (`objField` "kind")) `shouldBe` Nothing
        (planned >>= (`objField` "determined")) `shouldBe` Just Null
        asksOf planned `shouldBe` ["adult", "resident"]
        answered <- planOf "planned" [("adult", False)]
        (answered >>= (`objField` "determined")) `shouldBe` Just (Bool False)
        asksOf answered `shouldBe` []

    it "the language server's l4/queryPlan answers, of two rules with one name, for the one whose decision graph it drew, the plan and the decline alike" $ do
      -- The first rule named target may refuse, through the helper, and the
      -- second cannot.
      let overloads = T.unlines
            [ "GIVETH A BOOLEAN"
            , "helper MEANS REFUSE \"the helper is not modelled\""
            , ""
            , "GIVEN a IS A BOOLEAN"
            , "GIVETH A BOOLEAN"
            , "DECIDE target IF a AND helper"
            , ""
            , "GIVEN a IS A NUMBER"
            , "GIVETH A BOOLEAN"
            , "DECIDE target IF a > 1"
            ]
      withRuleFile overloads \uri _notify request -> do
        let planOfNth nth = drawRuleAt request uri overloads "target" nth >>= maybe (pure Nothing) (askPlan request "target")
        second <- planOfNth 1
        (second >>= (`objField` "kind")) `shouldBe` Nothing
        asksOf second `shouldBe` ["a GREATER THAN 1"]
        planOfNth 0 >>= (`shouldBe` Just (declinedWith "target"
          "No query plan for target: it may refuse to answer, with the reason \"the helper is not modelled\"."
          ["the helper is not modelled"]))
        secondAgain <- planOfNth 1
        (secondAgain >>= (`objField` "kind")) `shouldBe` Nothing
        asksOf secondAgain `shouldBe` ["a GREATER THAN 1"]

    -- A client draws the decision graph again on a change to the document,
    -- naming the document and its version only, as the VS Code extension
    -- does; or from the rule's lens.
    it "the language server's l4/queryPlan answers for the document as changed once the graph is drawn again, after an edit that adds a REFUSE and one that takes it away" $ do
      let answers = T.unlines
            [ "GIVETH A BOOLEAN"
            , "helper MEANS TRUE"
            , ""
            , "GIVEN a IS A BOOLEAN"
            , "GIVETH A BOOLEAN"
            , "DECIDE target IF a AND helper"
            ]
          refuses = T.replace "helper MEANS TRUE" "helper MEANS REFUSE \"the helper is not modelled\"" answers
      withRuleFile answers \uri notify request -> do
        planned <- drawRule request uri answers "target" >>= maybe (pure Nothing) (askPlan request "target")
        (planned >>= (`objField` "kind")) `shouldBe` Nothing
        asksOf planned `shouldBe` ["a", "helper"]
        didChange notify uri 2 refuses
        redrawn <- visualize request [Aeson.object ["uri" Aeson..= uri, "version" Aeson..= (2 :: Int)]]
        let redrawnAt = redrawn >>= (`objField` "result") >>= (`objField` "verDocId")
        (redrawnAt >>= (`objField` "version")) `shouldBe` Just (Number 2)
        declined <- maybe (pure Nothing) (askPlan request "target") redrawnAt
        declined `shouldBe` Just (declinedWith "target"
          "No query plan for target: it may refuse to answer, with the reason \"the helper is not modelled\"."
          ["the helper is not modelled"])
        didChange notify uri 3 answers
        redrawnAgain <- visualize request [Aeson.object ["uri" Aeson..= uri, "version" Aeson..= (3 :: Int)]]
        let redrawnAgainAt = redrawnAgain >>= (`objField` "result") >>= (`objField` "verDocId")
        (redrawnAgainAt >>= (`objField` "version")) `shouldBe` Just (Number 3)
        plannedOnChange <- maybe (pure Nothing) (askPlan request "target") redrawnAgainAt
        (plannedOnChange >>= (`objField` "kind")) `shouldBe` Nothing
        asksOf plannedOnChange `shouldBe` ["a", "helper"]
        plannedAgain <- drawRule request uri answers "target" >>= maybe (pure Nothing) (askPlan request "target")
        (plannedAgain >>= (`objField` "kind")) `shouldBe` Nothing
        asksOf plannedAgain `shouldBe` ["a", "helper"]

    it "the language server's l4/queryPlan declines a rule after an edit that adds a REFUSE to its own body, once the graph is drawn again on the change" $ do
      let answers = T.unlines
            [ "GIVEN a IS A BOOLEAN"
            , "GIVETH A BOOLEAN"
            , "DECIDE target IF a"
            ]
          refuses = T.replace "DECIDE target IF a" "DECIDE target IF IF a THEN REFUSE \"the rule is not modelled\" ELSE FALSE" answers
      withRuleFile answers \uri notify request -> do
        planned <- drawRule request uri answers "target" >>= maybe (pure Nothing) (askPlan request "target")
        (planned >>= (`objField` "kind")) `shouldBe` Nothing
        asksOf planned `shouldBe` ["a"]
        didChange notify uri 2 refuses
        redrawn <- visualize request [Aeson.object ["uri" Aeson..= uri, "version" Aeson..= (2 :: Int)]]
        let redrawnAt = redrawn >>= (`objField` "result") >>= (`objField` "verDocId")
        (redrawnAt >>= (`objField` "version")) `shouldBe` Just (Number 2)
        maybe (pure Nothing) (askPlan request "target") redrawnAt
          >>= (`shouldBe` Just (declinedWith "target"
                "No query plan for target: it may refuse to answer, with the reason \"the rule is not modelled\"."
                ["the rule is not modelled"]))

    -- l4/inlineExprs draws the graph again with a definition's body in place
    -- of its name.
    it "the language server's l4/queryPlan keeps the decline of a decision graph that l4/inlineExprs draws again" $ do
      let source = T.unlines
            [ "GIVETH A BOOLEAN"
            , "helper MEANS REFUSE \"the helper is not modelled\""
            , ""
            , "GIVEN a IS A BOOLEAN"
            , "GIVETH A BOOLEAN"
            , "DECIDE target IF a AND helper"
            ]
      withRuleFile source \uri _notify request ->
        lensArgsAt request uri source "target" 0 >>= traverse_ \args -> do
          drawn <- visualize request args
          let drawnAt = fromMaybe Null (drawn >>= (`objField` "result") >>= (`objField` "verDocId"))
          case inlinableUniques "helper" =<< toList (drawn >>= (`objField` "result")) of
            [helper] -> do
              inlined <- request "l4/inlineExprs" (Aeson.object ["uniques" Aeson..= [helper], "verDocId" Aeson..= drawnAt])
              (inlined >>= (`objField` "result")) `shouldSatisfy` maybe False (null . inlinableUniques "helper")
              askPlan request "target" drawnAt >>= (`shouldBe` Just (declinedWith "target"
                "No query plan for target: it may refuse to answer, with the reason \"the helper is not modelled\"."
                ["the helper is not modelled"]))
            other -> expectationFailure ("expected one node naming the helper that can be inlined, got " <> show other)

  -- A directive reads a list answer only so deep, so a REFUSE or a division by
  -- zero at the end of a long list stops it for a short list and not for a
  -- longer one. `l4 batch` reads each row's answer to the same depth as `l4 run`
  -- reads an #EVAL, so the two give the same verdict for every n, including the
  -- n on each side of the depth limit.
  describe "l4 run and l4 batch read a long list answer to the same depth" $ do
    let depthFixture = fixtureDir </> "refuse-depth.l4"
        depthRows = fixtureDir </> "refuse-depth-rows.json"
        verdictOf :: T.Text -> String
        verdictOf t
          | "The model refuses to answer:" `T.isInfixOf` t = "refuses"
          | "Division by zero" `T.isInfixOf` t = "division by zero"
          | otherwise = "answers"
        runVerdictsOf fixture = do
          Output _ sout _ <- runL4 bin ["run", fixture]
          let blocks = drop 1 (T.splitOn "Evaluation[" (T.pack (filter (/= '\r') sout)))
              result b = fst (T.breakOn "Trace:" (snd (T.breakOn "Result:" b)))
          pure (map (verdictOf . result) blocks)
        runVerdicts = runVerdictsOf depthFixture
        batchRowsOf :: FilePath -> FilePath -> String -> IO [Value]
        batchRowsOf fixture rowsFile entry = do
          Output _ sout _ <- runL4 bin ["batch", "-c", fixture, "-i", rowsFile, "-e", entry]
          pure [ row | l <- map (filter (/= '\r')) (lines sout)
                     , Right row <- [eitherDecode (BSL8.pack l)] ]
        batchRows = batchRowsOf depthFixture depthRows
        maybeFixture = fixtureDir </> "refuse-depth-maybe.l4"
        maybeRows = fixtureDir </> "refuse-depth-maybe-rows.json"
        rowResult row = case objField row "output" of
          Just (Array outs) | (o : _) <- toList outs -> objField o "result"
          _ -> Nothing
        batchVerdict :: Value -> String
        batchVerdict row = case rowResult row of
          Just (Object o)
            | Just (Object _) <- KeyMap.lookup (Key.fromString "refused") o
            , objField row "status" == Just (String "refused") -> "refuses"
            | Just (String e) <- KeyMap.lookup (Key.fromString "error") o -> verdictOf e
          Just (Array _) | objField row "status" == Just (String "success") -> "answers"
          other -> "unexpected: " <> take 300 (show other)
        -- each rule, with the verdicts `l4 run` gives for n = 200, 201, 202
        expected :: [(String, [String])]
        expected =
          [ ("refusal in the list",  ["refuses", "answers", "answers"])
          , ("refusal as the rest",  ["refuses", "refuses", "answers"])
          , ("division in the list", ["division by zero", "answers", "answers"])
          , ("division as the rest", ["division by zero", "division by zero", "answers"])
          ]

    it "l4 run reaches the end of the list for the smaller n and answers for the larger" $ do
      verdicts <- runVerdicts
      verdicts `shouldBe` concatMap snd expected

    forM_ expected \(entry, verdicts) ->
      it ("l4 batch gives the verdict l4 run gives for each n, for `" <> entry <> "`") $ do
        rows <- batchRows entry
        map batchVerdict rows `shouldBe` verdicts

    -- An answered row carries the list as deep as the service's direct path
    -- does: the numbers, then a null for the element and one for the rest of
    -- the list that the depth limit leaves unprinted.
    it "l4 batch answers a row past the limit with the numbers the depth limit reaches, then a null for the element and one for the rest" $ do
      rows <- batchRows "refusal in the list"
      case drop 1 rows of
        (row : _) -> case rowResult row of
          Just (Array xs) -> do
            let entries = toList xs
            length entries `shouldBe` 202
            take 200 entries `shouldBe` map (Number . fromInteger) [201, 200 .. 2]
            drop 200 entries `shouldBe` [Null, Null]
          other -> expectationFailure ("Expected a list answer, got " <> take 300 (show other))
        [] -> expectationFailure "Expected three rows"

    -- The rule's own JUST takes a level on both paths, so the refusal at the
    -- end of the list is reached one element sooner than in a bare list. l4
    -- batch reads a function's answer inside a JUST of its own, and only that
    -- outer JUST takes no level.
    it "l4 run and l4 batch reach a refusal one element sooner in a list inside the rule's own JUST" $ do
      runV <- runVerdictsOf maybeFixture
      rows <- batchRowsOf maybeFixture maybeRows "refusal in a MAYBE list"
      runV `shouldBe` ["refuses", "answers"]
      map batchVerdict rows `shouldBe` ["refuses", "answers"]

    it "l4 batch answers the row past that limit with the numbers one element sooner, then the two nulls" $ do
      rows <- batchRowsOf maybeFixture maybeRows "refusal in a MAYBE list"
      case drop 1 rows of
        (row : _) -> case rowResult row of
          Just (Array xs) -> do
            let entries = toList xs
            length entries `shouldBe` 201
            take 199 entries `shouldBe` map (Number . fromInteger) [200, 199 .. 2]
            drop 199 entries `shouldBe` [Null, Null]
          other -> expectationFailure ("Expected a list answer, got " <> take 300 (show other))
        [] -> expectationFailure "Expected two rows"

    -- An export with no inputs is asked for bare, not inside a JUST, so a JUST
    -- in its answer is the rule's own and takes a level, as it does for an
    -- #EVAL of the export. The fixture's list ends in a refusal one level below
    -- the depth read, so both answer.
    it "l4 batch gives the verdict l4 run gives for an export with no inputs whose answer is in its own JUST" $ do
      let fixture = fixtureDir </> "refuse-depth-no-inputs.l4"
          rowsFile = fixtureDir </> "refuse-depth-no-inputs-rows.json"
      Output _ rout _ <- runL4 bin ["run", fixture]
      Output _ bout _ <- runL4 bin ["batch", "-c", fixture, "-i", rowsFile, "-e", "wrapped"]
      let runResult = fst (T.breakOn "Trace:" (snd (T.breakOn "Result:" (T.pack (filter (/= '\r') rout)))))
          rows = [ row | l <- map (filter (/= '\r')) (lines bout)
                       , Right row <- [eitherDecode (BSL8.pack l)] ]
      runResult `shouldSatisfy` T.isInfixOf "JUST OF (LIST 200, 199"
      verdictOf runResult `shouldBe` "answers"
      map batchVerdict rows `shouldBe` ["answers"]

  -- `@lang en` says what a module that declares nothing already is, so
  -- `l4 check` hints that the line can go. It is a HINT: the check still
  -- succeeds, with the same exit code and the same JSON verdict it would give
  -- without the line. Without the controls below a hint that fired on every
  -- module would pass the first case, so they are the half that matters.
  describe "l4 check: a redundant @lang en" $ do
    let hintText = "A module that declares nothing is English; this line can go."

    it "hints that the line can go, at Hint severity, and the check still succeeds" $ do
      Output code sout serr <- runL4 bin ["check", langEnHintFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("Check succeeded." `isInfixOf`)
      serr `shouldSatisfy` (hintText `isInfixOf`)
      serr `shouldSatisfy` ("DiagnosticSeverity_Hint" `isInfixOf`)
      -- not a warning, and not anything louder
      serr `shouldNotSatisfy` ("DiagnosticSeverity_Warning" `isInfixOf`)
      serr `shouldNotSatisfy` ("DiagnosticSeverity_Error" `isInfixOf`)

    it "points at the @lang line" $ do
      Output _ _ serr <- runL4 bin ["check", langEnHintFixture]
      -- the fixture's third line, from its first column, and it ends on that
      -- same line: the range is rendered "line:col-line:col"
      serr `shouldSatisfy` ("3:1-3:" `isInfixOf`)

    it "leaves the JSON verdict at ok=true" $ do
      env <- jsonEnvelope bin ["check", langEnHintFixture, "--json"]
      objField env "ok" `shouldBe` Just (Bool True)
      case objField env "diagnostics" of
        Just (Array v) -> [t | String t <- toList v] `shouldSatisfy` any (T.pack hintText `T.isInfixOf`)
        other -> expectationFailure ("Expected diagnostics array, got " ++ show other)

    it "says nothing to a module that declares another language" $ do
      Output code _ serr <- runL4 bin ["check", "examples/ok/nlg-module-lang.l4"]   -- `@lang he`
      code `shouldBe` ExitSuccess
      serr `shouldNotSatisfy` (hintText `isInfixOf`)

    it "says nothing to a module that declares nothing" $ do
      Output code _ serr <- runL4 bin ["check", cleanFixture]
      code `shouldBe` ExitSuccess
      serr `shouldNotSatisfy` (hintText `isInfixOf`)

    it "says nothing on an `en` line in a module that also declares `he`" $ do
      Output code _ serr <- runL4 bin ["check", langEnThenHeFixture]
      code `shouldBe` ExitSuccess
      serr `shouldNotSatisfy` (hintText `isInfixOf`)

    it "warns that the earlier of two different `@lang` lines is overridden, naming both" $ do
      Output code _ serr <- runL4 bin ["check", langEnThenHeFixture]
      code `shouldBe` ExitSuccess
      serr `shouldSatisfy`
        ("declares two different languages with @lang: `en` here and `he` on line 4." `isInfixOf`)

    it "does not warn when every `@lang` line names the same language" $ do
      Output code _ serr <- runL4 bin ["check", langEnHintFixture]
      code `shouldBe` ExitSuccess
      serr `shouldNotSatisfy` ("two different languages" `isInfixOf`)

    it "warns that a percent pair with spaces inside it is plain text, naming the slot to write" $ do
      Output code _ serr <- runL4 bin ["check", "examples/not-ok/nlg/nlg_spaced_slot.l4"]
      code `shouldBe` ExitSuccess
      serr `shouldSatisfy`
        ("This wording has `% amount %`, with spaces inside the percent signs, so it prints as plain text." `isInfixOf`)
      serr `shouldSatisfy` ("A slot is written `%amount%`, with no spaces." `isInfixOf`)

    it "warns that a language tag nothing else backs may be the first word of a sentence" $ do
      Output code _ serr <- runL4 bin ["check", "examples/not-ok/nlg/nlg_lone_tag.l4"]
      code `shouldBe` ExitSuccess
      serr `shouldSatisfy`
        ("`@nlg:the` tags the wording on `over limit` as language `the`" `isInfixOf`)
      serr `shouldSatisfy` ("write `@nlg the …` with no colon." `isInfixOf`)

    it "names the declared tag when a lone tag differs from it only in case" $ do
      Output code _ serr <- runL4 bin ["check", langTagCaseFixture]
      code `shouldBe` ExitSuccess
      serr `shouldSatisfy`
        ("the module declares `@lang fr`: `FR` and `fr` differ only in case." `isInfixOf`)
      serr `shouldSatisfy` ("Write `@nlg:fr`, or leave the tag off" `isInfixOf`)
      serr `shouldNotSatisfy` ("add `@lang" `isInfixOf`)

  describe "l4 format" $ do
    it "prints a clean file to stdout as written" $ do
      src <- readFile cleanFixture
      Output code sout _ <- runL4 bin ["format", cleanFixture]
      code `shouldBe` ExitSuccess
      -- Carriage returns are dropped on both sides: the checkout may have
      -- CRLF line endings, which 'readFile' turns into LF on Windows.
      filter (/= '\r') sout `shouldBe` filter (/= '\r') src

    -- The output has the file's own line endings, compared byte for byte. On
    -- Windows, reading the file or writing stdout in text mode would turn LF
    -- into CRLF or the other way round.
    it "keeps LF and CRLF line endings as they are in the file" $
      withSystemTempDirectory "l4-format-line-endings" \dir ->
        forM_ [("lf.l4", "\n"), ("crlf.l4", "\r\n")] \(name, eol) -> do
          let file = dir </> name
              bytes = TE.encodeUtf8 $ T.intercalate eol
                [ "GIVETH A STRING"
                , "DECIDE `the city` IS \"São Paulo\""
                , ""
                ]
          BS.writeFile file bytes
          Output code sout _ <- runL4 bin ["format", file]
          code `shouldBe` ExitSuccess
          sout `shouldBe` T.unpack (TE.decodeUtf8 bytes)

    -- A postfix call used to lose its argument, and a call written between its
    -- arguments used to be printed head first, with exit code 0 and output that
    -- no longer checked (smucclaw/l4-ide#918). Each fixture covers one of the two.
    -- Carriage returns are dropped before comparing, as the file may be checked
    -- out with CRLF line endings (Windows).
    let formatsAsWritten fixture = do
          src <- readFile fixture
          Output code sout _ <- runL4 bin ["format", fixture]
          code `shouldBe` ExitSuccess
          filter (/= '\r') sout `shouldBe` filter (/= '\r') src
          tmp <- getTemporaryDirectory
          let formatted = tmp </> ("l4-cli-test-" ++ takeFileName fixture)
          writeFile formatted sout
          Output checkCode _ _ <- runL4 bin ["check", formatted]
          removePathForcibly formatted
          checkCode `shouldBe` ExitSuccess

    it "prints a postfix mixfix call back with its argument, and the output checks" $
      formatsAsWritten (fixtureDir </> "format-mixfix-postfix.l4")

    it "prints a binary and a chained mixfix call back in source order, and the output checks" $
      formatsAsWritten (fixtureDir </> "format-mixfix-infix.l4")

    it "writes nothing to stdout and exits non-zero on a broken file" $ do
      Output code _ _ <- runL4 bin ["format", garbageFixture]
      code `shouldSatisfy` (/= ExitSuccess)

    it "reproduces multi-clause DECIDE and MEANS groups byte-for-byte" $ do
      -- The parser fuses a clause group into one definition; formatting must
      -- still print every clause as written. Carriage returns are dropped on
      -- both sides so a CRLF checkout on Windows compares equal.
      let fixture = fixtureDir </> "multi-clause-format.l4"
      src <- readFile fixture
      Output code sout _ <- runL4 bin ["format", fixture]
      code `shouldBe` ExitSuccess
      filter (/= '\r') sout `shouldBe` filter (/= '\r') src

  ----------------------------------------------------------------------------
  -- One encoding, several languages.
  --
  -- The property that matters is not just "--lang he prints Hebrew" but the
  -- pair with it: a rule that has NO rendering in the requested language falls
  -- back to its default, so a half-finished translation produces a whole
  -- document rather than one with holes in it. The fixture carries one rule
  -- with both renderings and one with only English, so a single run shows
  -- both halves.
  --
  -- Asserted at the CLI rather than only in `NlgMultiplicitySpec` because the
  -- flag is the user surface, and because `l4 render` reaches the annotation
  -- through a completely different path from `l4 nlg` — the exporter in
  -- `L4.Export.Document`, not the linearizer. Both are language-aware for the
  -- same reason (`L4.Nlg.selectLanguage` moves the chosen rendering into the
  -- slot each already reads), and that shared reason is exactly the kind that
  -- looks fine until one of the two paths is changed.
  ----------------------------------------------------------------------------
  describe "l4 --lang (one encoding, several languages)" $ do
    it "l4 nlg selects the requested language" $ do
      Output code sout _ <- runL4 bin ["nlg", "--lang", "he", bilingualFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("עולה על הסף" `isInfixOf`)

    it "l4 nlg falls back for a rule with no rendering in that language" $ do
      Output code sout _ <- runL4 bin ["nlg", "--lang", "he", bilingualFixture]
      code `shouldBe` ExitSuccess
      -- `is small` is English-only; asking for Hebrew must still render it.
      sout `shouldSatisfy` ("is under the threshold" `isInfixOf`)

    it "l4 nlg with no --lang uses the default rendering" $ do
      Output code sout _ <- runL4 bin ["nlg", bilingualFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("exceeds the threshold" `isInfixOf`)
      sout `shouldNotSatisfy` ("עולה על הסף" `isInfixOf`)

    -- The frame words: the ones the linearizer supplies, not the author.
    -- `--lang he` renders them from the Hebrew phrasebook, a phrase at a time;
    -- the maqaf-final "ל־" meets its value with no space; a month is a frame
    -- word too; and a word with no entry stays English and is NAMED on stderr,
    -- so the gap is visible. With no flag nothing changes.
    it "l4 nlg --lang he renders the frame words from the phrasebook" $ do
      Output code sout serr <- runL4 bin ["nlg", "--lang", "he", bilingualFramesFixture]
      code `shouldBe` ExitSuccess
      map (filter (/= '\r')) (lines sout) `shouldBe`
        [ "150 עולה על הסף שווה ל־`TRUE`"
        , "לא 5 עולה על הסף"
        , "16 ביולי 2025"
        , "150 as string"
        ]
      serr `shouldSatisfy` ("have no he rendering and stay English: as, string" `isInfixOf`)

    -- A region on the tag, or on the request, changes neither the wording
    -- picked nor the frame words: one language, one set of frame words.
    it "l4 nlg --lang he and --lang he-IL both read a he-IL wording, with Hebrew frame words" $
      forM_ ["he", "he-IL"] $ \ lang -> do
        Output code sout _ <- runL4 bin ["nlg", "--lang", lang, bilingualFramesRegionFixture]
        code `shouldBe` ExitSuccess
        map (filter (/= '\r')) (lines sout) `shouldBe`
          [ "150 עולה על הסף שווה ל־`TRUE`"
          , "לא 5 עולה על הסף"
          ]

    it "l4 nlg with no --lang keeps English frame words and reports nothing" $ do
      Output code sout serr <- runL4 bin ["nlg", bilingualFramesFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("exceeds the threshold is equal to `TRUE`" `isInfixOf`)
      sout `shouldSatisfy` ("16 July 2025" `isInfixOf`)
      serr `shouldNotSatisfy` ("stay English" `isInfixOf`)

    it "l4 render reaches the same annotations, through the exporter" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", "--lang", "he", bilingualFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("עולה על הסף" `isInfixOf`)
      sout `shouldSatisfy` ("is under the threshold" `isInfixOf`)

    it "a language the file does not carry leaves the output unchanged" $ do
      -- The safety property for every existing caller: selection can only ever
      -- swap in a rendering that is actually there. `zz` is carried by nothing,
      -- so this must equal the no-flag output byte for byte.
      Output _ plain _ <- runL4 bin ["render", "--format", "text", bilingualFixture]
      Output _ asked _ <- runL4 bin ["render", "--format", "text", "--lang", "zz", bilingualFixture]
      asked `shouldBe` plain

  ----------------------------------------------------------------------------
  -- The HTML wrapper's own language (smucclaw/l4-ide#970).
  --
  -- `<html lang=...>` used to be the literal "en" whatever was rendered, so a
  -- Hebrew document arrived labelled English and with no `dir`, leaving the
  -- browser to guess direction from the characters. The label is what a screen
  -- reader picks a voice from and what `dir` hangs off, so it is not cosmetic.
  --
  -- Asserted here rather than as a golden because NO golden captures
  -- `renderHtml` at all (measured 2026-09-21: its only callers are this CLI
  -- verb and the LSP export handler), so a black-box CLI assertion is the only
  -- guard this wrapper has.
  ----------------------------------------------------------------------------
  describe "l4 render --format html (document language)" $ do
    let langModule = "examples/ok/nlg-module-lang.l4"   -- carries `@lang he`
        -- The `<html>` wrapper ALONE, not the whole document. Asserting "no
        -- `dir=` anywhere" would also forbid a per-element `dir="auto"` on a
        -- prose span, which is the natural remedy for a MIXED document and is
        -- not what any of these cases is about.
        -- (A Windows process ends the line with a carriage return; drop it.)
        htmlTag s = unwords [ filter (/= '\r') l | l <- lines s, "<html" `isPrefixOf` l ]

    it "labels a Hebrew rendering he and marks it right-to-left" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "html", "--lang", "he", langModule]
      code `shouldBe` ExitSuccess
      htmlTag sout `shouldBe` "<html lang=\"he\" dir=\"rtl\">"

    it "labels the document en when English is asked for, and puts no dir on the wrapper" $ do
      -- NOT "an English rendering", which is what this case used to be called:
      -- the fixture's own comment says `is small` has no English herald, so
      -- asking for English still renders that clause in Hebrew. The document is
      -- MIXED and the label follows the REQUEST — ruled 2026-09-21 and written
      -- up on doc/tutorials/natural-language-functions/optimising-natural-language-generation.md.
      Output code sout _ <- runL4 bin ["render", "--format", "html", "--lang", "en", langModule]
      code `shouldBe` ExitSuccess
      -- The absence of `dir` is half the assertion: `ltr` is the HTML default,
      -- so the attribute appearing at all is what means "this runs the other way".
      htmlTag sout `shouldBe` "<html lang=\"en\">"
      -- … and this is the mixture the label is being honest about.
      sout `shouldSatisfy` ("קטן מן הסף" `isInfixOf`)

    it "falls back to the module's own @lang when no --lang is given" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "html", langModule]
      code `shouldBe` ExitSuccess
      htmlTag sout `shouldBe` "<html lang=\"he\" dir=\"rtl\">"

    it "falls back to en for a module that declares no language" $ do
      -- bilingual.l4 tags its heralds individually and declares no `@lang`.
      Output code sout _ <- runL4 bin ["render", "--format", "html", bilingualFixture]
      code `shouldBe` ExitSuccess
      htmlTag sout `shouldBe` "<html lang=\"en\">"

    ------------------------------------------------------------------------
    -- A label the document cannot support.
    --
    -- `--lang he` on an all-English encoding used to emit
    -- `<html lang="he" dir="rtl">`: not merely a wrong label but a layout
    -- instruction, which moves an English full stop to the left end of its
    -- line. Measured with fribidi on regcf.l4, which has 0 Hebrew codepoints.
    -- Ruled 2026-09-21: when NOTHING in the module renders in the asked-for
    -- language, the document keeps the language it declares and stderr says so.
    ------------------------------------------------------------------------
    it "does not relabel a document for a language nothing in it renders" $ do
      -- clean.l4 carries no @nlg at all and declares no @lang.
      Output code sout serr <- runL4 bin ["render", "--format", "html", "--lang", "he", cleanFixture]
      code `shouldBe` ExitSuccess
      htmlTag sout `shouldBe` "<html lang=\"en\">"
      serr `shouldSatisfy` ("no renderings in \"he\"" `isInfixOf`)
      serr `shouldSatisfy` ("labelled \"en\"" `isInfixOf`)

    it "keeps the module's declared language when the asked-for one is carried by nothing" $ do
      Output code sout serr <- runL4 bin ["render", "--format", "html", "--lang", "zz", langModule]
      code `shouldBe` ExitSuccess
      htmlTag sout `shouldBe` "<html lang=\"he\" dir=\"rtl\">"
      serr `shouldSatisfy` ("no renderings in \"zz\"" `isInfixOf`)

    it "says nothing on stderr for a format that does not label its language" $ do
      -- `text`, `json` and `plan` carry the chosen WORDINGS and say nothing
      -- about which language they are, so the note would be noise — and this
      -- keeps `--format text --lang zz` byte-identical on both streams.
      Output code _ serr <- runL4 bin ["render", "--format", "text", "--lang", "zz", langModule]
      code `shouldBe` ExitSuccess
      serr `shouldNotSatisfy` ("no renderings" `isInfixOf`)

    ------------------------------------------------------------------------
    -- The flag's own hygiene. Before this, `--lang` was echoed verbatim into
    -- the attribute: `--lang 'he '` labelled the document `he ` AND silently
    -- lost `dir="rtl"`, because the direction lookup compared `"he "` against
    -- the table and missed. Exit 0, no diagnostic — a trailing space out of a
    -- shell variable is how it arrives.
    ------------------------------------------------------------------------
    it "trims a --lang value, so a trailing space does not cost the direction" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "html", "--lang", "he ", langModule]
      code `shouldBe` ExitSuccess
      htmlTag sout `shouldBe` "<html lang=\"he\" dir=\"rtl\">"

    it "lowercases the primary subtag, which also makes --lang HE select the Hebrew heralds" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "html", "--lang", "HE", langModule]
      code `shouldBe` ExitSuccess
      htmlTag sout `shouldBe` "<html lang=\"he\" dir=\"rtl\">"
      sout `shouldSatisfy` ("עולה על הסף" `isInfixOf`)

    it "labels the document with a region its Hebrew answers" $ do
      -- The module's wordings are `he`, and a request for `he-IL` reads them
      -- (`L4.Lexer.langMatchRank`), so the document is honestly `he-IL`, as
      -- typed, and nothing is reported.
      Output code sout serr <- runL4 bin ["render", "--format", "html", "--lang", "he-IL", langModule]
      code `shouldBe` ExitSuccess
      htmlTag sout `shouldBe` "<html lang=\"he-IL\" dir=\"rtl\">"
      serr `shouldNotSatisfy` ("no renderings" `isInfixOf`)

    it "passes a region subtag through unmangled, and falls back because nothing carries it" $ do
      -- Two things at once, and the name says both because the label alone would
      -- mislead: the reader keeps `fr-CA` as typed (the stderr note quotes it
      -- back verbatim), and the LABEL is still the module's `he`, because no
      -- wording in the module is in French.
      Output code sout serr <- runL4 bin ["render", "--format", "html", "--lang", "fr-CA", langModule]
      code `shouldBe` ExitSuccess
      htmlTag sout `shouldBe` "<html lang=\"he\" dir=\"rtl\">"
      serr `shouldSatisfy` ("no renderings in \"fr-CA\"" `isInfixOf`)

    it "rejects an empty or malformed --lang instead of putting it in the markup" $ do
      -- `he-`, `he--IL` and the over-long subtag are the SHAPE cases: every
      -- character is legal and the tag is still not one, so a character-class
      -- check alone would have let them into the attribute.
      forM_ ["", "  ", "-he", "he-", "he--IL", "abcdefghij", "he_IL", "en\"><script>"] \bad -> do
        Output code _ serr <- runL4 bin ["render", "--format", "html", "--lang", bad, langModule]
        code `shouldNotBe` ExitSuccess
        serr `shouldSatisfy` ("Invalid --lang value" `isInfixOf`)

  ----------------------------------------------------------------------------
  -- The AKN document's own language.
  --
  -- Akoma Ntoso identifies an EXPRESSION by `/akn/doc/main/<lang>@<version>`,
  -- where `<lang>` is an ISO 639-2 code. That literal was `eng` whatever was
  -- rendered, so a Hebrew act was identified as an English expression — the same
  -- defect as `<html lang="en">` (smucclaw/l4-ide#970), in the neighbouring
  -- writer, and equally silent: the XML is well formed either way.
  ----------------------------------------------------------------------------
  describe "l4 render --format akn (expression language)" $ do
    let langModule = "examples/ok/nlg-module-lang.l4"   -- carries `@lang he`
        frbrOf s = unwords [ l | l <- lines s, "FRBRExpression" `isInfixOf` l ]

    it "identifies a Hebrew expression as heb, from the module's own @lang" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "akn", langModule]
      code `shouldBe` ExitSuccess
      frbrOf sout `shouldSatisfy` ("/akn/doc/main/heb@" `isInfixOf`)
      frbrOf sout `shouldNotSatisfy` ("/akn/doc/main/eng@" `isInfixOf`)

    it "follows --lang, translating the subtag to the ISO 639-2 code" $ do
      Output _ he _ <- runL4 bin ["render", "--format", "akn", "--lang", "he", langModule]
      Output _ en _ <- runL4 bin ["render", "--format", "akn", "--lang", "en", langModule]
      frbrOf he `shouldSatisfy` ("/akn/doc/main/heb@" `isInfixOf`)
      frbrOf en `shouldSatisfy` ("/akn/doc/main/eng@" `isInfixOf`)

    it "says eng for a module that declares nothing" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "akn", bilingualFixture]
      code `shouldBe` ExitSuccess
      frbrOf sout `shouldSatisfy` ("/akn/doc/main/eng@" `isInfixOf`)

    it "puts the same language in the Manifestation URIs" $ do
      Output _ sout _ <- runL4 bin ["render", "--format", "akn", langModule]
      sout `shouldSatisfy` ("/akn/doc/main/heb@.xml" `isInfixOf`)
      sout `shouldNotSatisfy` ("eng@" `isInfixOf`)

  describe "l4 ast" $ do
    it "dumps a parsed AST for a clean file" $ do
      Output code sout _ <- runL4 bin ["ast", cleanFixture]
      code `shouldBe` ExitSuccess
      -- The dumper uses pretty-simple; any module will start with "MkModule".
      sout `shouldSatisfy` ("MkModule" `isInfixOf`)

  -- `l4 batch` and the REPL re-print the module and run the printed text. A
  -- CONSIDER's arms were printed comma-separated on one hanging indent, so in a
  -- CONSIDER inside an arm of another, the outer's later arms were read as more
  -- arms of the inner one, and an arm that ended in a comma list took the comma
  -- after it for another element. The expected answers are what `l4 run` gives
  -- on the fixture's own #EVALs, which the first test of each group pins.
  --
  -- Everything this needs is local to the block, so that it shares no line with
  -- the rest of the file: the fixtures are named here, and an answer is a
  -- `Value`, with a string standing for an exception or for text that is none
  -- of TRUE, FALSE, a number or a LIST of numbers.
  describe "a CONSIDER whose arms are printed back" $ do
    mRepl <- runIO $ do
      fromEnv <- lookupEnv "L4_REPL_BIN"
      case fromEnv of
        Just p  -> do ok <- doesFileExist p
                      pure (if ok then Just p else Nothing)
        Nothing -> do
          (code, out, _) <- readCreateProcessWithExitCode (proc "cabal" ["list-bin", "exe:jl4-repl"]) ""
          let path = takeWhile (`notElem` ("\r\n" :: String)) out
          ok <- doesFileExist path
          pure (if code == ExitSuccess && ok then Just path else Nothing)
    let noBranch = String "<a CONSIDER with no branch for its value>"
        one n    = Number n
        -- the answer a block of output spells
        answerOf :: T.Text -> Value
        answerOf t
          | Just rest <- T.stripPrefix "LIST " t
          , let elems = T.splitOn ", " rest
          , all (\e -> not (T.null e) && T.all isDigit e) elems
          = toJSON (map (read . T.unpack) elems :: [Integer])
          | t == "TRUE"  = Bool True
          | t == "FALSE" = Bool False
          | not (T.null t), T.all isDigit t = Number (fromInteger (read (T.unpack t)))
          | "has no branch" `T.isInfixOf` t = noBranch
          | otherwise = String ("<" <> t <> ">")
        -- what `l4 run` gives for each #EVAL of a file, in order
        runAnswers file = do
          Output _ sout _ <- runL4 bin ["run", file]
          let blocks = drop 1 (T.splitOn "Evaluation[" (T.pack (filter (/= '\r') sout)))
              result b = T.strip (fst (T.breakOn "Trace:" (T.drop (T.length "Result:") (snd (T.breakOn "Result:" b)))))
          pure (map (answerOf . result) blocks)
        -- what each row of `l4 batch` gives. A row that raises is `"status":"error"`
        -- with its message in the result, and it stops the batch unless `-c` says to
        -- go on; so a file with a raising row is run with `-c`, and every row is read.
        batchAnswers file inputs entry = do
          Output _ sout _ <- runL4 bin ["batch", "-c", file, "-i", inputs, "-e", entry]
          let result row = case objField row "output" of
                Just (Array outs) | (o : _) <- foldr (:) [] outs -> objField o "result"
                _ -> Nothing
              rowAnswer row = case (objField row "status", result row) of
                (_, Just (Object o))
                  | Just (String e) <- KeyMap.lookup (Key.fromString "error") o -> answerOf e
                (Just (String "success"), Just v) -> v
                _ -> String ("<" <> T.pack (take 300 (show (objField row "diagnostics"))) <> ">")
          pure [ rowAnswer row | l <- map (filter (/= '\r')) (lines sout)
                               , Right row <- [eitherDecode (BSL8.pack l)] ]
        -- what the REPL gives to each query, loading the file first. It runs in a
        -- directory of its own, because it keeps a history file in the one it is in.
        replAnswers repl file queries = withSystemTempDirectory "l4-repl-consider-arms" \work -> do
          absFile <- makeAbsolute file
          (Just hin, Just hout, Just herr, ph) <- createProcess (proc repl [absFile])
            { std_in = CreatePipe, std_out = CreatePipe, std_err = CreatePipe, cwd = Just work }
          hPutStr hin (unlines (queries <> [":quit"]))
          hClose hin
          hSetBinaryMode hout True
          hSetBinaryMode herr True
          (soutBytes, _) <- readOutputs hout herr
          _ <- waitForProcess ph
          -- the banner, then one reply after each prompt, then the last prompt's goodbye
          let out = T.pack (filter (/= '\r') (T.unpack (TE.decodeUtf8Lenient soutBytes)))
          pure (map (answerOf . T.strip) (take (length queries) (drop 1 (T.splitOn "jl4> " out))))
        inRepl file queries expected = case mRepl of
          Nothing   -> pendingWith "jl4-repl was not found: set L4_REPL_BIN, or build it with `cabal build jl4-repl`"
          Just repl -> replAnswers repl file queries `shouldReturn` expected

        types    = fixtureDir </> "batch-nested-consider-types.l4"
        silent   = fixtureDir </> "batch-nested-consider-silent.l4"
        listArms = fixtureDir </> "batch-consider-list-arms.l4"
        rows f   = fixtureDir </> ("batch-" ++ f ++ ".json")

        typesWant  = [one 1, one 2, one 3, one 4]
        -- Red Red, Red Blue (no arm for Blue in the inner one), Green, Blue
        silentWant = [Bool True, noBranch, Bool False, Bool True]
        listsWant  = [toJSON [1, 2 :: Integer], toJSON [3 :: Integer], toJSON [4, 5 :: Integer]]

        -- a WHERE under an arm; the three files differ in which arm holds it
        whereFile n = fixtureDir </> ("batch-consider-where-" ++ n ++ ".l4")
        whereRows n = rows ("consider-where-" ++ n)
        whereWant   = [one 0, one 20, one 50]
        whereQueries = [ "`late fee` 1000 0", "`late fee` 1000 10", "`late fee` 1000 45" ]
        whereArms   = ["first", "middle", "last"]

    -- the inner CONSIDER is on another type, so the outer's later arms did not
    -- type-check as its arms and every row was an error
    it "is read by l4 run as the rule says" $ do
      runAnswers types  `shouldReturn` typesWant
      runAnswers silent `shouldReturn` (silentWant <> [one 4])
      runAnswers listArms `shouldReturn` listsWant

    it "is read as written by l4 batch, when the inner one is on another type" $
      batchAnswers types (rows "nested-consider-types") "inner on another type" `shouldReturn` typesWant

    -- the inner CONSIDER is on the same type, so they did type-check, and the
    -- printed rule answered differently with no diagnostic
    it "is read as written by l4 batch, when the inner one is on the same type" $
      batchAnswers silent (rows "nested-consider-silent") "inner on the same type" `shouldReturn` silentWant

    -- the control: an inner CONSIDER that is the last arm was always printed right
    it "is read as written by l4 batch, when it is the last arm" $
      batchAnswers silent (rows "nested-consider-last") "inner last" `shouldReturn` [one 4]

    -- no nesting at all: the comma after an arm was read as the next element of
    -- the LIST the arm ended in
    it "is read as written by l4 batch, when an arm ends in a comma list" $
      batchAnswers listArms (rows "consider-list-arms") "list arms" `shouldReturn` listsWant

    it "is read as written by the REPL, when the inner one is on another type" $
      inRepl types
        [ "`inner on another type` 0 1", "`inner on another type` 0 9"
        , "`inner on another type` 1 1", "`inner on another type` 2 9" ]
        typesWant

    it "is read as written by the REPL, when the inner one is on the same type" $
      inRepl silent
        [ "`inner on the same type` 0 0", "`inner on the same type` 0 2"
        , "`inner on the same type` 1 0", "`inner on the same type` 2 0" ]
        silentWant

    it "is read as written by the REPL, when an arm ends in a comma list" $
      inRepl listArms [ "`list arms` 0", "`list arms` 1", "`list arms` 2" ] listsWant

    -- a WHERE under an arm: its line stood at the column of the arm's WHEN, which
    -- ends the definition, so any arm after it did not parse and every row failed.
    -- The last arm has none after it, and was always printed right.
    it "is read by l4 run as the rule says, with a WHERE under an arm" $
      forM_ whereArms \n -> runAnswers (whereFile n) `shouldReturn` whereWant

    forM_ whereArms \n -> do
      it ("is read as written by l4 batch, with a WHERE under the " ++ n ++ " arm") $
        batchAnswers (whereFile n) (whereRows n) "late fee" `shouldReturn` whereWant

      it ("is read as written by the REPL, with a WHERE under the " ++ n ++ " arm") $
        inRepl (whereFile n) whereQueries whereWant

  describe "l4 trace" $ do
    -- Both of these raise while forcing an address, before a frame for it is
    -- pushed. Post-processing used to fail on that, and the fallback gave a graph
    -- of one empty node with exit 0.
    -- A limit of 300 frames instead of a million, which took 12 s and 5.6 GB
    -- to trace. Which frame the limit falls on depends on the limit: at 300, as
    -- at a million, it is the update frame of `count up`, and the test fails
    -- without the split's fix for it; at 301 it is another frame, and it passes.
    it "traces a real stack overflow at an update frame, naming the call" $ do
      parent <- getEnvironment
      Output code sout _ <- runL4WithEnv (Just (("JL4_MAX_FRAME_DEPTH", "300") : filter ((/= "JL4_MAX_FRAME_DEPTH") . fst) parent)) bin ["trace", traceOverflowFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("count up` OF 1" `isInfixOf`)
      sout `shouldSatisfy` ("<error>" `isInfixOf`)
      sout `shouldNotSatisfy` ("trace unavailable" `isInfixOf`)

    it "traces a definition that needs itself, naming it" $ do
      Output code sout _ <- runL4 bin ["trace", traceLoopFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("label=\"x\\n" `isInfixOf`)
      sout `shouldSatisfy` ("<error>" `isInfixOf`)

    -- No known input makes a trace fail to build, so the test seam makes it
    -- fail: `l4 trace`, and nothing else, reads JL4_TEST_FAIL_TRACE_POSTPROCESS,
    -- and only the value 1. A graph of one node must not pass for a trace with
    -- exit 0.
    it "exits 1 with its error line when a trace cannot be built" $ do
      parent <- getEnvironment
      Output code sout serr <- runL4WithEnv (Just (("JL4_TEST_FAIL_TRACE_POSTPROCESS", "1") : parent)) bin ["trace", evalTraceFixture]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("Error: a trace could not be built" `isInfixOf`)
      sout `shouldSatisfy` ("trace unavailable" `isInfixOf`)

    -- The seam takes exactly "1": any other value is no seam.
    it "builds traces as usual when the test seam is set to anything but 1" $ do
      parent <- getEnvironment
      forM_ ["0", "", "true"] $ \v -> do
        Output code sout _ <- runL4WithEnv (Just (("JL4_TEST_FAIL_TRACE_POSTPROCESS", v) : parent)) bin ["trace", evalTraceFixture]
        code `shouldBe` ExitSuccess
        sout `shouldNotSatisfy` ("trace unavailable" `isInfixOf`)

    it "exits 1 with its error line when a trace written to --output-dir cannot be built" $ do
      parent <- getEnvironment
      tmp <- getTemporaryDirectory
      let outDir = tmp </> "l4-trace-unavailable-out"
      removePathForcibly outDir
      Output code _ serr <- runL4WithEnv (Just (("JL4_TEST_FAIL_TRACE_POSTPROCESS", "1") : parent)) bin ["trace", evalTraceFixture, "--format", "dot", "--output-dir", outDir]
      wrote <- doesFileExist (outDir </> "evaltrace-eval1.dot")
      removePathForcibly outDir
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("Error: a trace could not be built" `isInfixOf`)
      wrote `shouldBe` True

    it "refuses --format png without --output-dir" $ do
      Output code _ serr <- runL4 bin ["trace", cleanFixture, "--format", "png"]
      code `shouldSatisfy` (/= ExitSuccess)
      serr `shouldSatisfy` ("requires --output-dir" `isInfixOf`)

    it "refuses --format svg without --output-dir" $ do
      Output code _ serr <- runL4 bin ["trace", cleanFixture, "--format", "svg"]
      code `shouldSatisfy` (/= ExitSuccess)
      serr `shouldSatisfy` ("requires --output-dir" `isInfixOf`)

    it "defaults to DOT on stdout (redirect with >)" $ do
      -- trace on the eval fixture shouldn't error even without #EVALTRACE —
      -- it just produces no output but still exits 0.
      Output code _ _ <- runL4 bin ["trace", evalFixture]
      code `shouldBe` ExitSuccess

    -- The graph says a refusal is one, with its reason, as the text trace
    -- does, and does not label it as an error.
    it "labels a refusal in the DOT graph with its reason, not as an error" $ do
      Output code sout _ <- runL4 bin ["trace", fixtureDir </> "refuse-trace.l4", "--format", "dot"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("digraph" `isInfixOf`)
      sout `shouldSatisfy` ("↯ refused: not modelled" `isInfixOf`)
      sout `shouldNotSatisfy` ("<error>" `isInfixOf`)

    -- The root of each graph carries the directive's outcome. A refusal met
    -- only while the answer is read in full, below its head (inside a JUST,
    -- or at the end of a list), is the directive's outcome, so the root is
    -- labelled and filled as a refusal, and not as the answer's head.
    it "labels and fills the root as a refusal when it is met below the answer's head" $ do
      Output code sout _ <- runL4 bin ["trace", fixtureDir </> "refuse-trace-deep.l4", "--format", "dot"]
      code `shouldBe` ExitSuccess
      let roots = [ fst (T.breakOn "style=filled" (snd (T.breakOn "0 [label=" g)))
                  | g <- drop 1 (T.splitOn "digraph {" (T.pack sout)) ]
      length roots `shouldBe` 2
      forM_ roots $ \root -> do
        root `shouldSatisfy` T.isInfixOf "↯ refused: not modelled"
        root `shouldSatisfy` T.isInfixOf "#ffcccc"

    -- A reason is printed whole in the graph, every line of it, as it is in
    -- the text form of the trace.
    it "labels a refusal with every line of its reason" $ do
      Output code sout _ <- runL4 bin ["trace", fixtureDir </> "refuse-trace-lines.l4", "--format", "dot"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("↯ refused: not modelled\\nfor this year" `isInfixOf`)

  describe "l4 state-graph" $ do
    it "fails on a file without regulative rules" $ do
      Output code _ serr <- runL4 bin ["state-graph", cleanFixture]
      code `shouldSatisfy` (/= ExitSuccess)
      serr `shouldSatisfy` ("regulative" `isInfixOf`)

  -- `l4 nlg` must reproduce what jl4-test writes into a committed
  -- `.nlg.golden`, byte for byte: that equality is what lets anyone regenerate
  -- a golden without running the whole golden suite.
  describe "l4 nlg" $ do
    it "linearizes a clean module and exits 0" $ do
      Output code sout _ <- runL4 bin ["nlg", cleanFixture]
      code `shouldBe` ExitSuccess
      -- clean.l4 has no directives, so the payload is empty. That is the
      -- correct answer and not a failure: `nlg` linearizes DIRECTIVES.
      sout `shouldBe` ""

    it "refuses to emit prose for a module that does not typecheck" $
      expectFail bin ["nlg", errorFixture]

    it "reproduces the committed promissory-note NLG golden byte for byte" $
      expectNlgGolden bin nlgPromissorySource nlgPromissoryGolden

    it "reproduces the committed directive-showcase NLG golden byte for byte" $
      expectNlgGolden bin nlgShowcaseSource nlgShowcaseGolden

  -- An @nlg on a rule head's INPUT, which is the one placement the two
  -- projections used to disagree about (smucclaw/l4-ide#972). `l4 render` read it
  -- as the rule's sentence and `l4 nlg` as the input's gloss, so a positional
  -- call printed the rule's bare name. These assert the AGREEMENT, from both
  -- sides, because only one side has a golden: the `.nlg.golden` beside the
  -- fixture pins the `l4 nlg` column and nothing anywhere pins `l4 render`'s.
  --
  -- Rows 5, 7, 8 and 12 of the fixture are the repaired ones; row 13 and the
  -- `AKA` rows are the controls, and they are the assertions that fail if the
  -- repair is widened into an unconditional promotion.
  describe "an @nlg on a rule head's input" $ do
    -- Windows ends a process's lines with a carriage return, which would sit
    -- between a needle and the line break it expects; drop it on the way in.
    let lf (Output c o e) = Output c (filter (/= '\r') o) e
        nlgOf   = lf <$> runL4 bin ["nlg", nlgHeadPlacementSource]
        renderOf = lf <$> runL4 bin ["render", "--format", "text", nlgHeadPlacementSource]

    it "reaches l4 nlg at a POSITIONAL call site, whichever side of the input it sits" $ do
      Output code sout _ <- nlgOf
      code `shouldBe` ExitSuccess
      -- Trailing the head (row 5), under the input (row 7), the DECIDE spelling
      -- (row 8) and the two-input case (row 12). The argument sits in the
      -- sentence's slot — a heralded call in a directive reads as its sentence
      -- (`L4.Nlg.substituteNlgDirective`) — so these pin the sentence as the
      -- whole line, with nothing appended.
      sout `shouldSatisfy` endsLine "row five saw 200"
      sout `shouldSatisfy` endsLine "row seven saw 200"
      sout `shouldSatisfy` endsLine "row eight saw 200"
      sout `shouldSatisfy` endsLine "row twelve saw 200 over 100"

    it "reaches l4 nlg at a NAMED-argument call site without printing twice" $ do
      Output _ sout _ <- nlgOf
      -- The sentence MOVES rather than being copied: leaving it on the input as
      -- well printed it once as the heading and again as the input's gloss.
      sout `shouldSatisfy` ("row five saw `amount` where `amount` is 200" `isInfixOf`)
      sout `shouldSatisfy` ("row seven saw `amount` where `amount` is 200" `isInfixOf`)

    it "renders the same sentences through l4 render, which is the point" $ do
      Output code sout _ <- renderOf
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("Row five saw [amount]" `isInfixOf`)
      sout `shouldSatisfy` ("Row seven saw [amount]" `isInfixOf`)
      sout `shouldSatisfy` ("Row eight saw [amount]" `isInfixOf`)
      sout `shouldSatisfy` ("Row twelve saw [amount] over [floor]" `isInfixOf`)

    it "reads the placements that already worked the same way, argument in the slot" $ do
      Output _ sout _ <- nlgOf
      sout `shouldSatisfy` endsLine "row one saw 200"
      sout `shouldSatisfy` endsLine "row three saw 200"
      sout `shouldSatisfy` endsLine "row four saw 200"
      sout `shouldSatisfy` endsLine "row six saw 200"
      sout `shouldSatisfy` endsLine "row nine saw 200"

    it "keeps a rule's OWN sentence when it also heralds itself (row 13)" $ do
      Output _ sout _ <- nlgOf
      -- The rule's own annotation is found first, so nothing is moved and the
      -- inner herald stays the input's gloss. An unconditional promotion would
      -- overwrite the outer one with the inner.
      sout `shouldSatisfy` endsLine "row thirteen the rule saw 200"
      sout `shouldSatisfy` ("row thirteen the input" `isInfixOf`)

    it "reads a herald on an AKA head as the rule's sentence at every call shape (#978)" $ do
      Output _ nlgOut _ <- nlgOf
      Output _ renOut _ <- renderOf
      -- Row 10: the herald lands on the AKA's NAME. `L4.Nlg.decideNlg` searches
      -- that position, so `l4 render` finds it and `l4 nlg` fills its slot;
      -- before, render lost it and nlg printed "row ten saw `amount` with 200".
      -- A call through the alias reads the same.
      nlgOut `shouldNotSatisfy` ("row ten saw `amount` with 200" `isInfixOf`)
      nlgOut `shouldSatisfy` (unlines ["row ten saw 200", "row ten saw `amount` where `amount` is 200", "row ten saw 200"] `isInfixOf`)
      renOut `shouldSatisfy` ("Row ten saw [amount] if amount is more than 100." `isInfixOf`)
      -- Row 11: the herald above the head lands on the declaration. A `WITH`
      -- call used to print the bare name, "`row eleven` where ...".
      nlgOut `shouldSatisfy` endsLine "row eleven saw 200"
      nlgOut `shouldSatisfy` ("row eleven saw `amount` where `amount` is 200" `isInfixOf`)
      nlgOut `shouldNotSatisfy` ("`row eleven` where" `isInfixOf`)
      renOut `shouldSatisfy` ("Row eleven saw [amount] if amount is more than 100." `isInfixOf`)

    it "heads a WITH call with the herald without re-expanding an input's gloss (row 13)" $ do
      Output _ nlgOut _ <- nlgOf
      nlgOut `shouldSatisfy` ("row thirteen the rule saw `amount` where row thirteen the input is 200" `isInfixOf`)

    it "reads a GIVEN gloss as the input's label, never as the rule's sentence (row 14)" $ do
      Output _ nlgOut _ <- nlgOf
      Output _ renOut _ <- renderOf
      -- The head names no input, so the type checker hoists the GIVEN name
      -- into it; the gloss must not be taken for the rule's herald on that
      -- account (smucclaw/l4-ide#977). Positional: the bare name. WITH: the
      -- gloss labels the input. Render: the rule's own body.
      nlgOut `shouldSatisfy` endsLine "`row fourteen` with 200"
      nlgOut `shouldSatisfy` ("`row fourteen` where the sum of money is 200" `isInfixOf`)
      nlgOut `shouldNotSatisfy` ("the sum of money with 200" `isInfixOf`)
      renOut `shouldNotSatisfy` (" if the sum of money" `isInfixOf`)
      renOut `shouldSatisfy` ("Row fourteen if amount is more than 100" `isInfixOf`)

    it "reads an own-line gloss under a GIVEN list's LAST input as that input's (rows 15, 16)" $ do
      Output _ nlgOut _ <- nlgOf
      Output _ renOut _ <- renderOf
      -- Ruled 2026-10-02: indented past the GIVEN keyword, it describes the
      -- input above it, with a GIVETH next (row 15) or without (row 16).
      -- Before, row 15's was dropped and row 16's became the rule's sentence.
      nlgOut `shouldSatisfy` ("`row fifteen` where `floor` is 100 and the sum of money is 200" `isInfixOf`)
      nlgOut `shouldSatisfy` (joinLines ["`row sixteen` with 200", "`row sixteen` where the sum of money is 200"] `isInfixOf`)
      -- Render describes each rule by its own body.
      renOut `shouldSatisfy` ("Row fifteen if amount is more than floor" `isInfixOf`)
      renOut `shouldSatisfy` ("Row sixteen if amount is more than 100" `isInfixOf`)
      renOut `shouldNotSatisfy` ("means the sum of money" `isInfixOf`)

    it "still reads one at the GIVEN keyword's column as the rule's sentence (row 17)" $ do
      Output _ nlgOut _ <- nlgOf
      Output _ renOut _ <- renderOf
      nlgOut `shouldSatisfy` endsLine "row seventeen saw 200"
      renOut `shouldSatisfy` ("Row seventeen saw [amount] if amount is more than 100." `isInfixOf`)

  -- An @nlg on a MIXFIX definition, read at its call sites. A mixfix call
  -- resolves to the operator's canonical name (`the lower of _ and _`), while the
  -- herald table was keyed on the definition's head keyword alone (`the lower
  -- of`), so an interleaved call never found its herald and printed the pattern
  -- with the arguments after it, or, where the herald sat on the head, with its
  -- slots unfilled. The `OF` spelling and a `WITH` call resolve to the head
  -- keyword and always worked; they are rows here so a repair that keys on the
  -- canonical name ONLY would fail them.
  --
  -- Whole-output equality, not `isInfixOf`: the failure being guarded is a line
  -- that reads plausibly and is wrong, and an infix test would not see a wrong
  -- line sitting beside a right one.
  describe "an @nlg on a mixfix definition" $ do
    let -- Lines of `l4 nlg`'s output with any carriage return dropped, as the house idiom does.
        nlgLines fixture = do
          Output code sout _ <- runL4 bin ["nlg", fixture]
          code `shouldBe` ExitSuccess
          pure (map (filter (/= '\r')) (lines sout))
        -- One line per #EVAL in the fixtures, in order. The first seven are the
        -- interleaved calls, then the nested one, then the OF and WITH calls.
        interleaved =
          [ "the smaller of 840 and 160"
          , "the amount by which 840 exceeds 160"
          , "840 less 160"
          , "840 and 160 together"
          , "the first of 840 with 160"
          , "the bare 840 and 160"
          , "the greater of 3 and 4"
          , "the smaller of the smaller of 5 and 6 and 7"
          ]
        ofCalls =
          [ "the smaller of 840 and 160"
          , "the amount by which 840 exceeds 160"
          ]
        lowerWith = "the smaller of `a` and `b` where `a` is 840 and `b` is 160"
        exceedsWith = "the amount by which `a` exceeds `b` where `a` is 840 and `b` is 160"
        -- The prefix control with its herald after the last input: positional,
        -- then WITH. Across an IMPORT the WITH call used to print the herald a
        -- second time, as the label of `b`.
        gapRows =
          [ "the gap between 840 and 160"
          , "the gap between `a` and `b` where `a` is 840 and `b` is 160"
          ]

    it "fills the herald's slots at a call in the same module" $ do
      rows <- nlgLines nlgMixfixLocalFixture
      rows `shouldBe` interleaved ++ ofCalls ++ [lowerWith, exceedsWith] ++ gapRows

    it "fills the herald's slots at a call across an IMPORT" $ do
      rows <- nlgLines nlgMixfixImportFixture
      rows `shouldBe` interleaved ++ ofCalls ++ [lowerWith, exceedsWith] ++ gapRows

    -- The other reader of a herald at a call site: `l4 render`, for a call in the
    -- body of another rule. The fixtures end in one rule per call shape, named
    -- "render ...". A rule's bullet is "• Render lower means ..."; the bullet is
    -- not what is being tested, so the row is the text after it.
    let renderRows fixture = do
          Output code sout _ <- runL4 bin ["render", "--format", "text", fixture]
          code `shouldBe` ExitSuccess
          pure [ drop 1 (dropWhile (/= ' ') l)
               | l <- map (filter (/= '\r')) (lines sout)
               , " Render " `isInfixOf` l ]
        expectedRenderRows =
          [ "Render lower means the smaller of [n] and 100."
          , "Render exceeds means the amount by which [n] exceeds 100."
          , "Render shortfall means 100 less [n]."
          , "Render plus means [n] and 100 together."
          , "Render first means the first of [n] with 100."
          , "Render bare means the bare [n] and 100."
          , "Render greater means the greater of [n] and 100."
          , "Render nested means the smaller of the smaller of [n] and 100 and 200."
          , "Render of [n] means the smaller of [n] and 100."
          , "Render exceeds with [n] equals (the amount by which a exceeds b where a is n and b is 100) + 1."
          , "Render gap with [n] equals (the gap between a and b where a is n and b is 100) + 1."
          , "Render lower with [n] equals (the smaller of a and b where a is n and b is 100) + 1."
          , "Render half selector means the span's size's half."
          , "Render third selector means the span's size's third."
          , "Render exceeds direct means the amount by which a exceeds b where a is n and b is 100."
          , "Render gap direct means the gap between a and b where a is n and b is 100."
          , "Render lower direct means the smaller of a and b where a is n and b is 100."
          , "Render point is a Pt with:"
          ]

    it "is read by l4 render at a call in the body of another rule" $ do
      rows <- renderRows nlgMixfixLocalFixture
      rows `shouldBe` expectedRenderRows

    it "is read by l4 render at such a call across an IMPORT" $ do
      rows <- renderRows nlgMixfixImportFixture
      rows `shouldBe` expectedRenderRows

    it "is read by l4 render in the example the syntax reference links" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", nlgMixfixDocExample]
      code `shouldBe` ExitSuccess
      filter (/= '\r') sout `shouldSatisfy` ("The price we charge means the smaller of [price] and 100." `isInfixOf`)

  -- The checker names such a call by its pattern (`_ less _`), a name that no one
  -- wrote. The call reads as written instead, as `l4 render` reads it, and an
  -- input of more than one part is bracketed.
  describe "a mixfix call with no @nlg" $
    it "reads as it was written in l4 nlg, with its inputs kept apart" $ do
      Output code sout _ <- runL4 bin ["nlg", nlgMixfixCallFixture]
      code `shouldBe` ExitSuccess
      map (filter (/= '\r')) (lines sout) `shouldBe`
        [ "Ann is eligible for Medicare"
        , "the bare 3 and 4"
        , "3 percent"
        , "`less` with 3 and 4"
        , "`less` with 3 and 4"
        , "(3 less 4) percent"
        , "3 less (4 percent)"
        , "10 less (5 less 2)"
        , "10 minus (5 less 2)"
        , "(10 less 5) minus 2"
        , "(the sum of 3 and 4) percent"
        , "(3 less 4) is at least 5"
        , "not (`TRUE` unless `FALSE`)"
        , "(not `TRUE`) unless `FALSE`"
        , "(`TRUE` and `FALSE`) unless `TRUE`"
        , "`f2` with (3 less 4) and 5"
        , "(`f2` with 3 and 4) less 5"
        , "(3 doubled) less 4"
        , "(3 less 4) doubled"
        , "(`TRUE` unless (`TRUE` or `FALSE`)) is shown"
        , "list of 3 and (the bare 4 and 5)"
        , "(3 boxed) 's `width` less 2"
        , "(if `TRUE` then 1 else 2) less 3"
        ]

  -- A rule shown under "Imported definitions" is rendered from its own module's
  -- copy of the tree, so it must read as it does when that module is rendered on
  -- its own. A WITH call made in the middle of a chain used to print the herald
  -- of a function two modules down a second time, because only the module being
  -- rendered had its heralds moved onto their rules.
  describe "l4 render of a rule imported through two modules" $ do
    let midRows fixture = do
          Output code sout _ <- runL4 bin ["render", "--format", "text", "--include-imports", fixture]
          code `shouldBe` ExitSuccess
          pure [ dropWhile (not . Char.isAlpha) l
               | l <- map (filter (/= '\r')) (lines sout)
               , "Mid rule " `isInfixOf` l ]
        expected = ["Mid rule equals (the gap between a and b where a is n and b is 100) + 1."]

    it "reads the same when the middle module is the one rendered" $ do
      rows <- midRows nlgTransMid
      rows `shouldBe` expected

    it "reads the same when the top module is the one rendered" $ do
      rows <- midRows nlgTransTop
      rows `shouldBe` expected

  -- A herald is found by the definition a call resolved to. It used to be found
  -- by the call's name and its number of arguments, so any definition with the
  -- same name read the herald of another one: a record, a rule of the drafter's
  -- own beside an imported one, a library function reused for something else.
  describe "a herald belongs to the definition the call resolved to" $ do
    let -- The rows of `l4 render` whose heading starts with one of these words.
        renderedRows fixture needles = do
          Output code sout _ <- runL4 bin ["render", "--format", "text", fixture]
          code `shouldBe` ExitSuccess
          pure [ row
               | l <- map (filter (/= '\r')) (lines sout)
               , let row = dropWhile (not . Char.isAlpha) l
               , any (`isPrefixOf` row) needles ]
        nlgRows fixture = do
          Output code sout _ <- runL4 bin ["nlg", fixture]
          code `shouldBe` ExitSuccess
          pure (map (filter (/= '\r')) (lines sout))

    it "reads a WITH body that builds a record as a record, not as a call to a rule named like it" $ do
      rows <- renderedRows nlgOwnerMain ["Own origin shift", "Own band around"]
      rows `shouldBe`
        [ "Own origin shift is a Pt with:"
        , "Own band around is a range with:"
        ]

    -- The drafter's own `LESS`, `is in` and `sum` have no herald. The prelude's
    -- do, on sets and lists; a call to the drafter's reads as an unheralded call.
    it "gives a definition with no herald no sentence from a prelude definition of the same name" $ do
      rows <- renderedRows nlgOwnerMain ["Own net price", "Own working age", "Own total"]
      rows `shouldBe`
        [ "Own net price means [price] LESS 20."
        , "Own working age if [age] is in 65."
        , "Own total means sum of total."
        ]

    it "gives a #EVAL of a definition with no herald no sentence from a prelude definition of the same name" $ do
      rows <- nlgRows nlgOwnerMain
      take 3 rows `shouldBe`
        [ "100 LESS 20"
        , "5 is in 10"
        , "`sum` with 5"
        ]

    -- Same pattern, same name, different types, each with a herald: the call
    -- reads the one it resolved to, from this module or from the library.
    it "reads the herald of the overload a call resolved to, one in this module and one imported" $ do
      rows <- renderedRows nlgOwnerMain ["Own first name", "Own cap", "Own first word", "Own floor"]
      rows `shouldBe`
        [ "Own first name means whichever of [s] and m comes first in the alphabet."
        , "Own cap means the smaller of [n] and 100."
        , "Own first word means whichever of [s] and m comes first in the alphabet, written plainly."
        , "Own floor means the smaller number of [n] and 100."
        ]

    it "reads the herald of the overload a #EVAL resolved to, one in this module and one imported" $ do
      rows <- nlgRows nlgOwnerMain
      drop 3 rows `shouldBe`
        [ "whichever of x and y comes first in the alphabet"
        , "the smaller of 3 and 4"
        , "whichever of x and y comes first in the alphabet, written plainly"
        , "the smaller number of 3 and 4"
        ]

    -- The same, for two overloads of one mixfix pattern in a single module.
    it "reads the herald of the overload a call resolved to, both written in one module" $ do
      nlg <- nlgRows nlgOwnerOverload
      nlg `shouldBe`
        [ "the smaller number of 3 and 4"
        , "whichever of x and y comes first in the alphabet"
        ]
      ren <- renderedRows nlgOwnerOverload ["Own cap", "Own first name"]
      ren `shouldBe`
        [ "Own cap means the smaller number of [n] and 100."
        , "Own first name means whichever of [s] and m comes first in the alphabet."
        ]

    -- A positional call builds a record only if its head is the record's
    -- constructor. These records share a name with a function that is not one:
    -- the library's `Pt` and the prelude's `range`.
    it "reads a positional call to a function named like a record as a call, not as building the record" $ do
      rows <- renderedRows nlgPositionalMain ["Pos shift", "Pos numbers"]
      rows `shouldBe`
        [ "Pos shift means Pt with n and 100."
        , "Pos numbers means the whole numbers from 1 to [n]."
        ]

    it "still reads a positional call to the record's own constructor as building it" $ do
      rows <- renderedRows nlgPositionalMain ["Pos point", "Pos band"]
      rows `shouldBe`
        [ "Pos point is a Pt with:"
        , "Pos band is a range with:"
        ]

  -- A herald is the sentence for a CALL: its slots are bound by the call's
  -- arguments. A rule that is named but not called, passed to `filter` or
  -- `foldr` or given a second name, has no arguments to bind them, and used to
  -- read as its sentence with the slot names of its definition in it
  -- ("for which x is even holds"), which says something the author did not write.
  -- What a rendering must never change. A reader of the document has nothing but
  -- these words, so each row is a rule whose meaning a flat rendering would change
  -- or lose, read as a whole line: an infix test would not see a wrong line beside
  -- a right one.
  describe "l4 render keeps a rule's meaning" $ do
    let rowOf heading = do
          Output code sout _ <- runL4 bin ["render", "--format", "text", renderMeaningFixture]
          code `shouldBe` ExitSuccess
          pure (unlines (takeWhile (not . null) (dropWhile (not . (heading `isInfixOf`)) (map (filter (/= '\r')) (lines sout)))))

    it "keeps the right operand of a subtraction or a division in brackets" $ do
      rowOf "Right nested minus" >>= (`shouldSatisfy` ("equals a − (b − c)." `isInfixOf`))
      rowOf "Right nested division" >>= (`shouldSatisfy` ("equals a ÷ (b × c)." `isInfixOf`))
      rowOf "Right nested divide by quotient" >>= (`shouldSatisfy` ("equals a ÷ (b ÷ c)." `isInfixOf`))

    it "says where a group of the other connective starts and ends" $ do
      rowOf "And of or in a condition" >>= (`shouldSatisfy` ("If a and either b or c: 1;" `isInfixOf`))
      rowOf "Or of and in a condition" >>= (`shouldSatisfy` ("If either a or b, and c: 1;" `isInfixOf`))
      rowOf "Not of and in a condition" >>= (`shouldSatisfy` ("If it is not the case that both a and b: 1;" `isInfixOf`))
      rowOf "Not as a whole rule" >>= (`shouldSatisfy` ("neither a nor b." `isInfixOf`))
      rowOf "Rule with not of an and" >>= (`shouldSatisfy` ("it is not the case that both a and (b or c)." `isInfixOf`))

    it "spells a possessive to fit the word, and leaves an author's alone" $ do
      rowOf "The rate on the facts" >>= (`shouldSatisfy` ("the contribution facts' rate" `isInfixOf`))
      rowOf "The age of the witness" >>= (`shouldSatisfy` ("the witness's age" `isInfixOf`))

    it "keeps a denial to the one operand of an OR it covers" $
      rowOf "Denial of one operand" >>= (`shouldSatisfy` ("If (it is not the case that the facts are not met for the contribution facts) or b: 1;" `isInfixOf`))

    it "does not take a name ending in over for a preposition" $
      rowOf "Old enough" >>= (`shouldSatisfy` ("I am 18 or over for the contribution facts." `isInfixOf`))

    it "gives each nested calculation words of its own in l4 nlg" $ do
      Output code sout _ <- runL4 bin ["nlg", renderMeaningFixture]
      code `shouldBe` ExitSuccess
      take 6 (lines (filter (/= '\r') sout)) `shouldBe`
        [ "10 minus (5 minus 2)"
        , "(10 minus 5) minus 2"
        , "the product of 4 and (5 minus 2)"
        , "(the product of 4 and 5) minus 2"
        , "the result of dividing 12 by (6 minus 2)"
        , "(the result of dividing 12 by 6) minus 2"
        ]

    it "makes a unit of time agree with the number 1 in a sentence" $ do
      Output code sout _ <- runL4 bin ["nlg", renderMeaningFixture]
      code `shouldBe` ExitSuccess
      let out = filter (/= '\r') sout
      out `shouldSatisfy` ("the date 1 month after" `isInfixOf`)
      out `shouldSatisfy` ("the date 2 months after" `isInfixOf`)

    it "keeps a subtraction in the order it was written" $
      rowOf "Difference in prose" >>= (`shouldSatisfy` ("If a − b is more than 0: more;" `isInfixOf`))

    it "keeps the drafter's name for a role" $ do
      rowOf "The applicant is eligible" >>= (`shouldSatisfy` ("(a) the applicant is a citizen; and" `isInfixOf`))
      rowOf "Discount" >>= (`shouldSatisfy` ("If the buyer's age is at least 65: the amount × 0.1;" `isInfixOf`))

    it "tells a deadline of zero from no deadline at all" $ do
      rowOf "At once" >>= (`shouldSatisfy` ("the Tenant must pay the rent immediately." `isInfixOf`))
      rowOf "No deadline at all" >>= (`shouldSatisfy` ("the Tenant must pay the rent. Failing" `isInfixOf`))

    it "says who is in breach, and what follows an obligation" $ do
      rowOf "With a deadline and a chain" >>= (`shouldSatisfy` ("(a) Once that is done, the Landlord must repair the roof within 30." `isInfixOf`))
      rowOf "With a deadline and a chain" >>= (`shouldSatisfy` ("(b) Failing that, the Tenant is in breach." `isInfixOf`))

    it "reads a day that exists as that day, and no other as a day" $ do
      rowOf "A real date" >>= (`shouldSatisfy` ("29 February 2024" `isInfixOf`))
      rowOf "A date that rolls over" >>= (`shouldNotSatisfy` ("29 February 2025" `isInfixOf`))

  -- The two surfaces read one document: `l4 render` with no flags is the Render
  -- tab's default, so an import is left out but still informs the file's own rules.
  describe "l4 render and imports" $ do
    it "writes the document, and fails, when an imported module does not check" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", renderBrokenImportFixture]
      code `shouldNotBe` ExitSuccess
      filter (/= '\r') sout `shouldSatisfy` ("Still fine means 1." `isInfixOf`)

    let run args = do
          Output code sout _ <- runL4 bin (["render", "--format", "text"] ++ args ++ [nlgTransTop])
          code `shouldBe` ExitSuccess
          pure (filter (/= '\r') sout)

    it "leaves imported rules out by default" $
      run [] >>= (`shouldNotSatisfy` ("Mid rule" `isInfixOf`))

    it "shows them when asked" $ do
      run ["--include-imports"] >>= (`shouldSatisfy` ("Mid rule" `isInfixOf`))
      run ["--include-import", "nlg-trans-mid"] >>= (`shouldSatisfy` ("Mid rule" `isInfixOf`))

    it "numbers sections and clauses unless told not to" $ do
      run [] >>= (`shouldSatisfy` ("1. " `isInfixOf`))
      run ["--no-number-clauses"] >>= (`shouldNotSatisfy` ("1. " `isInfixOf`))

  -- What the renderer does with the shape of a document, none of which reads an
  -- author's words: a name or a sentence is printed as it stands.
  describe "l4 render house style" $ do
    let render format = do
          Output code sout _ <- runL4 bin ["render", "--format", format, renderHouseStyleFixture]
          code `shouldBe` ExitSuccess
          pure (filter (/= '\r') sout)

    -- The marks that tell the renderer's words from an author's are internal, and
    -- a noncharacter in a document prints as a box.
    it "leaves none of its internal marks in any format" $
      forM_ ["text", "html", "akn", "json"] $ \format -> do
        out <- render format
        filter (`elem` ['\xFDD0', '\xFDD1']) out `shouldBe` ""

    it "puts its own connecting words into the document's language, in every format" $
      forM_ ["text", "html", "akn"] $ \format -> do
        Output code sout _ <- runL4 bin ["render", "--format", format, "--lang", "he", renderHebrewWordsFixture]
        code `shouldBe` ExitSuccess
        let out = filter (/= '\r') sout
        out `shouldSatisfy` ("; \1488\1493" `isInfixOf`)         -- "; or"
        out `shouldSatisfy` ("\1506\1501 5" `isInfixOf`)         -- "with 5"
        out `shouldNotSatisfy` ("; or" `isInfixOf`)
        filter (`elem` ['\xFDD0', '\xFDD1']) out `shouldBe` ""

    it "keeps those words in English without --lang" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", renderHebrewWordsFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("; or" `isInfixOf`)
      sout `shouldSatisfy` ("the threshold is passed with 5" `isInfixOf`)

    it "keeps a provision's own labels and lead-in, and generates no letters for them" $ do
      out <- render "text"
      out `shouldSatisfy` ("Transfer falls within an exception where such securities are transferred:\n    (1) to the issuer of the securities, for the transfer; or\n    (2) to an accredited investor, for the transfer." `isInfixOf`)

    it "keeps a negation outside the statement it denies" $
      render "text" >>= (`shouldSatisfy` ("Plain negation if it is not the case that the person is a hotel." `isInfixOf`))

    it "reads a negative wording an author wrote as an @nlg" $
      render "text" >>= (`shouldSatisfy` ("(a) the person is not a hotel; and\n    (b) the person is licensed." `isInfixOf`))

    it "lays out cases and ladders with short results as decision tables, in order" $ do
      out <- render "text"
      out `shouldSatisfy` ("The fee by status depends on the status:\n    | the status | Result |" `isInfixOf`)
      out `shouldSatisfy` ("| otherwise, if age is at least 18 | adult  |" `isInfixOf`)

    it "opens with an interpretation section" $ do
      out <- render "text"
      out `shouldSatisfy` ("§ 1  Interpretation\n\nIn this document, unless the context otherwise requires:" `isInfixOf`)
      out `shouldSatisfy` ("The following are taken as given:\n\n1. The person is a hotel." `isInfixOf`)

    it "moves long constant data to a Schedule, and says so where it is used" $ do
      out <- render "text"
      out `shouldSatisfy` ("The rate for [n] means item number [n] of the rate table (Schedule 1)." `isInfixOf`)
      out `shouldSatisfy` ("§ 3  Schedule 1: The rate table" `isInfixOf`)

    it "fills a pattern's slots so that an input's name cannot read as more of its words" $ do
      out <- render "text"
      out `shouldSatisfy` ("The later schedule applies to the status when assessed on [assessed on] and the pass expires on [expiring on], depending on the status:" `isInfixOf`)
      out `shouldSatisfy` ("the later schedule applies to Active when assessed on [on date] and the pass expires on 0." `isInfixOf`)

    it "gives a name that ends in a preposition its inputs, and keeps a code's capitals" $
      render "text" >>= (`shouldSatisfy` ("The band for the C1 sector means 1." `isInfixOf`))

    it "links a citation its file maps to a web address, keeping the address's case" $
      render "html" >>= (`shouldSatisfy` ("<a href=\"https://example.com/Acts/Grants#S4\">Grants Act 2024, s 4(1)</a>" `isInfixOf`))

    it "puts the rendering's own words into the document's language" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", "--lang", "he", bilingualFixture]
      code `shouldBe` ExitSuccess
      filter (/= '\r') sout `shouldNotSatisfy` (" if amount" `isInfixOf`)

  describe "an @nlg on its own line above a rule" $ do
    let rows = do
          Output code sout _ <- runL4 bin ["render", "--format", "text", nlgOwnLineFixture]
          code `shouldBe` ExitSuccess
          pure (map (filter (/= '\r')) (lines sout))

    it "belongs to that rule after a section heading, a name or a DECLARE" $ do
      out <- rows
      out `shouldSatisfy` any ("The first constant means 1." `isInfixOf`)
      out `shouldSatisfy` any ("The second constant means the first constant." `isInfixOf`)
      out `shouldSatisfy` any ("The third constant means the second constant." `isInfixOf`)
      out `shouldSatisfy` any ("The declared constant means 4." `isInfixOf`)

    it "prints a rule's @ref with the rule, written above it or below its signature" $ do
      out <- rows
      out `shouldSatisfy` any ("Source: Grants Act 2024, s 4(1)" `isInfixOf`)
      out `shouldSatisfy` any ("Source: Grants Act 2024, s 5" `isInfixOf`)

    it "fills a slot with the input it names, not a rule or a field of that name" $ do
      out <- rows
      out `shouldSatisfy` any ("the day 3 for the tenant" `isInfixOf`)

  describe "a rule named but not called" $ do
    it "reads as its name in l4 nlg" $ do
      Output code sout _ <- runL4 bin ["nlg", nlgBareReference]
      code `shouldBe` ExitSuccess
      map (filter (/= '\r')) (lines sout) `shouldBe`
        [ "the items of list of 1, 2 and 4 for which `even` holds"
        , "the items of list of 1, 5 and 3 combined from the right with `max`, starting from 0"
        , "`the span` 's `size` 's `half`"
        ]

    it "reads as its name in l4 render" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", nlgBareReference]
      code `shouldBe` ExitSuccess
      [ dropWhile (not . Char.isAlpha) l
        | l <- map (filter (/= '\r')) (lines sout), "Own " `isInfixOf` l ] `shouldBe`
        [ "Own evens means the items of [xs] for which even holds."
        , "Own biggest means the items of [xs] combined from the right with max, starting from 0."
        , "Own mapper means fmap."
        ]

  -- An operand of an arithmetic phrase says where it starts and ends, or two
  -- calculations with different answers read alike.
  describe "l4 nlg and nested arithmetic" $ do
    let rows = do
          Output code sout _ <- runL4 bin ["nlg", nlgArithGrouping]
          code `shouldBe` ExitSuccess
          pure (map (filter (/= '\r')) (lines sout))

    it "reads each grouping as it is written" $
      rows >>= (`shouldBe`
        [ "10 minus (5 minus 2)"
        , "(10 minus 5) minus 2"
        , "the product of 4 and (5 minus 2)"
        , "(the product of 4 and 5) minus 2"
        , "the sum of 4 and (5 minus 2)"
        , "(the sum of 4 and 5) minus 2"
        , "10 minus (the sum of 5 and 2)"
        , "the sum of (10 minus 5) and 2"
        , "the result of dividing 12 by (6 minus 2)"
        , "(the result of dividing 12 by 6) minus 2"
        , "the product of (the sum of 4 and 5) and 2"
        , "the sum of 4 and (the product of 5 and 2)"
        , "(the result of 12 modulo 5) minus 1"
        , "the result of 12 modulo (5 minus 1)"
        , "the result of (10 minus 4) modulo 3"
        , "10 minus (the result of 4 modulo 3)"
        , "10 minus 4 is greater than 5"
        ])

    it "gives no two groupings the same words" $ do
      out <- rows
      length (nub out) `shouldBe` length out

  -- A call's arguments, an IF's ELSE and a rule's own sentence do not say where
  -- they end, so "minus" after one would read as part of it.
  describe "l4 nlg and operands that are not arithmetic" $ do
    let rows = do
          Output code sout _ <- runL4 bin ["nlg", nlgArithOperands]
          code `shouldBe` ExitSuccess
          pure (map (filter (/= '\r')) (lines sout))

    it "reads each grouping as it is written" $
      rows >>= (`shouldBe`
        [ "(`f2` with 2 and 5) minus 3"
        , "`f2` with 2 and (5 minus 3)"
        , "(5 doubled) minus 2"
        , "(5 minus 2) doubled"
        , "5 minus (2 doubled)"
        , "(twice 5) minus 2"
        , "twice (5 minus 2)"
        , "(if `TRUE` then 1 else 10) minus 3"
        , "if `TRUE` then 1 else 10 minus 3"
        , "(the sum of 5 and 2) doubled"
        , "the sum of 5 and (2 doubled)"
        , "the sum of (`f2` with 2 and 5) and 3"
        , "`f2` with 2 and the sum of 5 and 3"
        , "2 less (3 minus 5)"
        , "(2 less 3) minus 5"
        ])

    it "gives no two groupings the same words" $ do
      out <- rows
      length (nub out) `shouldBe` length out

  describe "l4 render and operands that are not arithmetic" $ do
    let rows = do
          Output code sout _ <- runL4 bin ["render", "--format", "text", renderArithOperands]
          code `shouldBe` ExitSuccess
          pure (map (filter (/= '\r')) (lines sout))
        hasRow r = rows >>= (`shouldSatisfy` any (r `isInfixOf`))

    it "brackets a call, a sentence or an IF beside an operator" $ do
      hasRow "Call then minus equals (f2 for 2 and x) − 3."
      hasRow "Sentence then minus equals (twice [x]) − 3."
      hasRow "If then minus equals (if c then 1 else 10) − x."
      hasRow "Year then minus equals (the year of d) − 1."
      hasRow "Call then minus then call equals a − (f2 for b and c) − d."

    it "brackets arithmetic given to a call or a sentence" $ do
      hasRow "Minus in a call means f2 for 2 and (x − 3)."
      hasRow "Minus in a sentence means twice (x − 3)."
      hasRow "Months less one means the date (n − 1) months after [d]"
      hasRow "Minus of a call of minus equals a − (f2 for b and (c − d))."

    it "leaves arithmetic inside arithmetic as the formula has it" $
      hasRow "Times of minus equals 4 × (x − 2)."

    it "brackets a call named like a maths function unless it reads as f(x)" $ do
      hasRow "Round then minus equals (round for a and b) − c."
      hasRow "Minus in a round means round for a and (b − c)."
      hasRow "Floor then minus equals (the floor of [x]) − 3."
      hasRow "Minus in a floor means the floor of (x − 3)."
      hasRow "Exp then minus equals (e raised to the power of [x]) − 3."
      hasRow "Minus in exp means e raised to the power of (x − 3)."

    it "brackets a mod beside a × or a ÷, which do not reassociate with it" $ do
      hasRow "Times of mod equals a × (b mod c)."
      hasRow "Mod of times equals (a × b) mod c."
      hasRow "Mod then times equals (a mod b) × c."
      hasRow "Mod of a product equals a mod (b × c)."
      hasRow "Mod then divided equals (a mod b) ÷ c."
      hasRow "Mod of a quotient equals a mod (b ÷ c)."
      hasRow "Quotient then mod equals (a ÷ b) mod c."
      hasRow "Divided by a mod equals a ÷ (b mod c)."

    it "brackets a mod beside a + or a −, where the word could reach further" $ do
      hasRow "Plus of mod equals a + (b mod c)."
      hasRow "Minus of mod equals a − (b mod c)."
      hasRow "Mod then minus equals (a mod b) − c."
      hasRow "Mod of a difference equals (a − b) mod c."

  -- A denial in more than one word, next to AND or OR, is bracketed, so that it
  -- cannot be read as denying what follows it as well.
  describe "l4 render and the scope of a NOT" $ do
    let rows = do
          Output code sout _ <- runL4 bin ["render", "--format", "text", renderNotScope]
          code `shouldBe` ExitSuccess
          pure (map (filter (/= '\r')) (lines sout))
        hasRow r = rows >>= (`shouldSatisfy` any (r `isInfixOf`))

    it "brackets a denied call beside OR or AND" $ do
      hasRow "(a) If (it is not the case that the Act governs for n) or b: 1;"
      hasRow "(a) If (it is not the case that the Act governs for n) and b: 1;"

    it "brackets a denied AND beside OR" $
      hasRow "(a) If (it is not the case that both the Act governs for n and c) or b: 1;"

    it "brackets a denied call inside a group" $
      hasRow "(a) If a and either (it is not the case that the Act governs for n) or b: 1;"

    it "brackets a denied OR beside AND or OR" $ do
      hasRow "(a) If (neither the Act governs for n nor b) and c: 1;"
      hasRow "(a) If (n is not one of 1 or 2) or b: 1;"
      hasRow "(a) If (it is not the case that the Act governs for n) and (neither b nor c) and d: 1;"

    it "brackets an IMPLIES or an IF inside a group" $ do
      hasRow "(a) If neither p nor (q implies r): 1;"
      hasRow "(a) If neither (q implies r) nor p: 1;"
      hasRow "(a) If it is not the case that both p and (q implies r): 1;"
      hasRow "(a) If s and either (q implies r) or p: 1;"
      hasRow "(a) If neither (if q then r else s) nor p: 1;"
      hasRow "(a) If not (p or q) implies r: 1;"

    it "leaves a denial that is already delimited as it was" $ do
      hasRow "(a) If neither the Act governs for n nor b: 1;"
      hasRow "(a) If a is false or b: 1;"

  -- A denial, an IMPLIES or an IF that fills a slot is bracketed when the
  -- sentence goes on after the slot, so that the rest of the sentence cannot
  -- read as part of it. A slot at the end of the sentence is left as it was.
  describe "l4 render and a condition in a sentence's slot" $ do
    let rows = do
          Output code sout _ <- runL4 bin ["render", "--format", "text", slotScope]
          code `shouldBe` ExitSuccess
          pure (map (filter (/= '\r')) (lines sout))
        hasRow r = rows >>= (`shouldSatisfy` any (r `isInfixOf`))

    it "brackets a denial in a slot the sentence goes on after" $ do
      hasRow "Denial in the slot if (it is not the case that the Act governs for n) is disclosed."
      hasRow "Denial of the sentence if it is not the case that the Act governs for n is disclosed."
      hasRow "Denial in the first slot if (it is not the case that the Act governs for n) is told [p]."
      hasRow "Denial of the two-slot sentence if it is not the case that the Act governs for n is told [p]."
      hasRow "Denial in the middle slot if [p] outweighs (it is not the case that the Act governs for n) in law."

    it "brackets a denial in a pattern's hole the pattern goes on after" $ do
      hasRow "Denial in the hole if (it is not the case that the Act governs for n) is published."
      hasRow "Denial of the pattern if it is not the case that the Act governs for n is published."

    it "brackets a denied OR or an IMPLIES in such a slot" $ do
      hasRow "Denied or in the slot if (neither the Act governs for n nor q) is disclosed."
      hasRow "Denied or around the sentence if neither the Act governs for n nor [q] is disclosed."
      hasRow "Implies in the slot if (the Act governs for n implies q) is disclosed."
      hasRow "Implies around the sentence if the Act governs for n implies [q] is disclosed."

    it "brackets an AND in such a slot, so that it is not read as the sentence beside an AND" $ do
      hasRow "And in the slot if (p and (it is not the case that the Act governs for n)) is disclosed implies r."
      hasRow "And beside the slot if p and (it is not the case that the Act governs for n) is disclosed implies r."
      hasRow "Last slot then and if ([p] is told it is not the case that the Act governs for n and r) is disclosed."

    it "brackets a call that ends with such a condition, in such a slot" $ do
      hasRow "Call ending in a denial in the slot if (fb for it is not the case that the Act governs for n) is disclosed."
      hasRow "Call around a denied sentence if fb for it is not the case that the Act governs for n is disclosed."
      hasRow "Call ending in an implies in the slot if (fb for p and (q implies r)) is disclosed."
      hasRow "Call around an and with the sentence if fb for p and (q implies r) is disclosed."
      hasRow "And in the last slot if ([p] is told (it is not the case that the Act governs for n) and r) is disclosed."

    it "leaves a slot at the end of the sentence, and a delimited denial, as they were" $ do
      hasRow "Denial in the last slot if [p] is told it is not the case that the Act governs for n."
      hasRow "One word denied if p is false is disclosed."
      hasRow "Inequality in the slot if n is not 3 is disclosed."

  describe "l4 nlg and a condition in a sentence's slot" $
    it "brackets a denial, an IMPLIES, an IF, an OR, or a call ending in one, in a slot the sentence goes on after" $ do
      Output code sout _ <- runL4 bin ["nlg", slotScope]
      code `shouldBe` ExitSuccess
      map (filter (/= '\r')) (lines sout) `shouldBe`
        [ "(not `the Act governs` with 3) is disclosed"
        , "not `the Act governs` with 3 is disclosed"
        , "(not `the Act governs` with 3) is told `TRUE`"
        , "not `the Act governs` with 3 is told `TRUE`"
        , "`TRUE` is told not `the Act governs` with 3"
        , "(`TRUE` implies `FALSE`) is disclosed"
        , "`TRUE` implies `FALSE` is disclosed"
        , "(if `TRUE` then `FALSE` else `TRUE`) is disclosed"
        , "if `TRUE` then `FALSE` else `TRUE` is disclosed"
        , "(`TRUE` or `FALSE`) is disclosed"
        , "`TRUE` or `FALSE` is disclosed"
        , "(`fb` with `TRUE` or `FALSE`) is disclosed"
        , "`fb` with `TRUE` or `FALSE` is disclosed"
        ]

  -- A slot is the end of the sentence only when nothing of the sentence comes
  -- after it, words or another slot. And a call with a sentence of its own has
  -- no closing word when the slot at the end of its sentence holds a condition
  -- that has none, so in such a slot it is bracketed as a whole.
  describe "l4 render and a slot that another slot comes after" $ do
    let rows = do
          Output code sout _ <- runL4 bin ["render", "--format", "text", slotScopeSentence]
          code `shouldBe` ExitSuccess
          pure (map (filter (/= '\r')) (lines sout))
        hasRow r = rows >>= (`shouldSatisfy` any (r `isInfixOf`))

    it "brackets a denial in a slot that a slot, or punctuation and a slot, comes after" $ do
      hasRow "Juxt inside if (it is not the case that the Act governs for n) [q]."
      hasRow "Juxt outside if it is not the case that the Act governs for n [q]."
      hasRow "Comma inside if (it is not the case that the Act governs for n), [q]."
      hasRow "Comma outside if it is not the case that the Act governs for n, [q]."
      hasRow "Paren inside if (it is not the case that the Act governs for n) ([q])."
      hasRow "Paren outside if it is not the case that the Act governs for n ([q])."

    it "leaves a denial in the last slot as it was" $
      hasRow "Juxt last if [q] it is not the case that the Act governs for n."

  describe "l4 nlg and a sentence in a slot" $
    it "brackets a sentence whose last slot holds a condition, and a condition in a slot another slot comes after" $ do
      Output code sout _ <- runL4 bin ["nlg", slotScopeSentence]
      code `shouldBe` ExitSuccess
      map (filter (/= '\r')) (lines sout) `shouldBe`
        [ "(it is shown that `TRUE` or (`FALSE` and `TRUE`)) is shown"
        , "it is shown that `TRUE` or (`FALSE` and `TRUE`) is shown"
        , "(`TRUE` is told not (`FALSE` and `TRUE`)) is shown"
        , "`TRUE` is told not (`FALSE` and `TRUE`) is shown"
        , "`TRUE` not `FALSE`"
        , "(not `FALSE`) `TRUE`"
        , "not `FALSE` `TRUE`"
        , "(not `FALSE`), `TRUE`"
        , "not `FALSE`, `TRUE`"
        ]

  describe "library sentences at a call" $ do
    let nlgRows = do
          Output code sout _ <- runL4 bin ["nlg", nlgLibraryWording]
          code `shouldBe` ExitSuccess
          pure (map (filter (/= '\r')) (lines sout))

    it "reads a count of one without a plural" $
      nlgRows >>= (`shouldBe`
        [ "the date 1 month after 31 January 2025 (capped at the last day of that month)"
        , "the date 1 year after 29 February 2024 (capped at the last day of that month)"
        , "a one-entry dictionary mapping 1 to a"
        , "the date 1 day after 31 January 2025"
        , "the date 1 day before 31 January 2025"
        , "the date 1 day after 31 January 2025"
        , "the date 1 month after 31 January 2025 (capped at the last day of that month)"
        , "the last day of the month 1 month after the month of 31 January 2025"
        , "the date 1 day after 31 January 2025"
        ])

    it "reads a dictionary alias by its sentence in l4 render too" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", nlgLibraryWording]
      code `shouldBe` ExitSuccess
      let out = filter (/= '\r') sout
      out `shouldSatisfy` ("One entry means a one-entry dictionary mapping 1 to a." `isInfixOf`)
      out `shouldSatisfy` ("From pairs means a dictionary holding the entries list of PAIR where fst is 1 and snd is a." `isInfixOf`)

    it "lets a module use singleton and fromList at two types" $ do
      Output code _ _ <- runL4 bin ["check", libraryAliasTwoTypes]
      code `shouldBe` ExitSuccess

    it "looks up what singleton and fromList build" $ do
      Output code sout _ <- runL4 bin ["run", libraryAliasTwoTypes]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("JUST OF \"a\"" `isInfixOf`)
      sout `shouldSatisfy` ("JUST OF 2" `isInfixOf`)
      length (filter ("JUST OF 250" `isInfixOf`) (lines sout)) `shouldSatisfy` (>= 2)

    it "renders a deeply nested call without its time doubling at each level" $ do
      finished <- timeout 60000000 (runL4 bin ["render", "--format", "text", renderDeepNesting])
      case finished of
        Nothing -> expectationFailure "l4 render did not finish in 60 s"
        Just (Output code sout _) -> do
          code `shouldBe` ExitSuccess
          sout `shouldSatisfy` ("[p] is shown" `isInfixOf`)

  -- smucclaw/l4-ide#1068: clause columns decide which rule a HENCE or LEST
  -- belongs to. A nested rule keeps one written at its own clauses, and ends
  -- at one written at the clauses of the rule it is nested in. Before, the
  -- innermost open rule took it, with exit 0 everywhere. `l4 run` prints a
  -- rule without brackets, so each case runs a #TRACE in which the Seller
  -- delivers, and pins the rule left over whole: the Seller's LEST is gone
  -- from it exactly when it was the Seller's. The fixtures are the same as on
  -- unstable; where one has no such #TRACE, it is appended in a copy.
  describe "HENCE and LEST belong to the rule whose clauses they line up with" $ do
    let lastResult sout =
          case [ unwords (words (unlines (takeWhile (not . null . words) rest)))
               | ("Result:" : rest) <- tails (lines (filter (/= '\r') sout)) ] of
            [] -> ""
            results -> last results
        residualOf args = do
          Output code sout _ <- runL4 bin ("run" : args)
          code `shouldBe` ExitSuccess
          pure (lastResult sout)
        residualAfterDelivery fixture contract =
          withSystemTempDirectory "l4-lest-layout" \dir -> do
            src <- readFile fixture
            let file = dir </> takeFileName fixture
            writeFile file (src <> "\n#TRACE " <> contract <> " AT 0 WITH\n  PARTY Seller DOES delivery AT 1\n")
            residualOf [file]

    it "gives the issue's outer LEST to the Seller, and the Buyer's own LEST to the Buyer" $
      residualOf [lestLayoutRepro] >>= (`shouldBe`
        "PARTY Buyer MUST payment (EXACTLY 100) WITHIN 7 HENCE FULFILLED LEST (PARTY Buyer MUST payment (EXACTLY 120) WITHIN 14)")

    it "gives the LEST after a rule written on its HENCE's line to the outer rule" $
      residualAfterDelivery lestLayoutFixture "sameLine" >>= (`shouldBe`
        "PARTY Buyer MUST payment 100 WITHIN 7 HENCE FULFILLED")

    it "chains a HENCE written at the nested rule's own clauses after that rule" $
      residualAfterDelivery lestLayoutFixture "henceChain" >>= (`shouldBe`
        "PARTY Buyer MUST payment 100 WITHIN 7 HENCE (PARTY Seller MUST delivery WITHIN 9)")

    it "keeps a nested rule's LEST at its own clauses when the outer rule's clauses hang right of them" $
      residualAfterDelivery lestLayoutHanging "hanging" >>= (`shouldBe`
        "PARTY Buyer MUST payment WITHIN 7 HENCE FULFILLED LEST (BREACH BY Buyer)")

    it "so a missed delivery in that layout is the Seller's breach, not the Buyer's" $ do
      Output code sout _ <- runL4 bin ["run", lestLayoutHanging]
      code `shouldBe` ExitSuccess
      unwords (words (filter (/= '\r') sout)) `shouldSatisfy`
        ("surpassed the deadline of party Seller who had to do obligatory action MUST delivery" `isInfixOf`)

    it "refuses a HENCE at the outer rule's clauses after its LEST, naming the rule" $ do
      Output code _ serr <- runL4 bin ["check", lestLayoutHenceAfterLest]
      code `shouldBe` ExitFailure 1
      filter (/= '\r') serr `shouldSatisfy`
        ("This HENCE lines up with the clauses of the rule that starts with PARTY at line 8, column 3. It comes after that rule's LEST. Write HENCE before LEST. If what follows HENCE is a rule, or ends with one, put it in brackets, or that rule can take the LEST." `isInfixOf`)
      serr `shouldSatisfy` ("Code:     parse/hence-after-lest" `isInfixOf`)

    -- smucclaw/l4-ide#1074 (F2): on a rule's first line, a HENCE after its
    -- LEST is that rule's, and the refusal names it; before, it named the
    -- rule outside.
    it "refuses a HENCE after the LEST on a nested rule's first line, naming that rule" $ do
      Output code _ serr <- runL4 bin ["check", clauseLayoutHeadline]
      code `shouldBe` ExitFailure 1
      filter (/= '\r') serr `shouldSatisfy`
        ("This HENCE is part of the rule that starts with PARTY at line 10, column 9, because it is on that rule's first line. It comes after that rule's LEST. Write HENCE before LEST. If what follows HENCE is a rule, or ends with one, put it in brackets, or that rule can take the LEST." `isInfixOf`)
      serr `shouldSatisfy` ("Code:     parse/hence-after-lest" `isInfixOf`)

    -- smucclaw/l4-ide#1074 (F1): a second LEST on a nested rule's first line
    -- is that rule's, where before it went to the outer rule with exit 0.
    it "refuses a second LEST on a nested rule's first line, naming that rule" $ do
      Output code _ serr <- runL4 bin ["check", clauseLayoutSecondLest]
      code `shouldBe` ExitFailure 1
      filter (/= '\r') serr `shouldSatisfy`
        ("This LEST is part of the rule that starts with PARTY at line 10, column 9, because it is on that rule's first line. That rule already has a LEST, and a rule has one. To give it to the rule that one is nested in, write it on a line of its own at column 3, in line with that rule's clauses." `isInfixOf`)
      serr `shouldSatisfy` ("Code:     parse/second-lest" `isInfixOf`)

    -- smucclaw/l4-ide#1074 (F3): a LEST at column 1 belongs to no rule. This
    -- file used to be accepted, with exit 0, and its LEST, meant for the
    -- Seller, was the LEST of the Buyer's rule nested in the Seller's HENCE.
    -- At the Seller's clauses it is the Seller's, with no brackets needed.
    it "refuses a LEST left of its definition, naming the rule above it and where to write it" $ do
      Output code _ serr <- runL4 bin ["check", clauseLayoutOutside]
      code `shouldBe` ExitFailure 1
      filter (/= '\r') serr `shouldSatisfy`
        ("This LEST is at column 1, so it does not belong to any rule. To make it the LEST of the rule that starts with PARTY at line 9, column 3, write it at column 3, in line with that rule's clauses." `isInfixOf`)
      serr `shouldSatisfy` ("Code:     parse/hence-or-lest-belongs-to-no-rule" `isInfixOf`)

  describe "l4 batch" $ do
    -- A rule in an expression prints on one line, so each break its operands
    -- need has to be a hard one: a soft one collapses and jams their tokens.
    it "reads back a rule whose clauses hold WITH, WHERE, BRANCH and LET" $ do
      Output code sout serr <- runL4 bin ["batch", batchRuleOperandsFixture, "--inputs", breachInputsFixture]
      code `shouldBe` ExitSuccess
      unless ("\"status\":\"success\"" `isInfixOf` sout) $
        expectationFailure (sout ++ "\n--- stderr ---\n" ++ serr)

    -- A rule prints on one line, where an argument of its action that has parts
    -- of its own reads as one with the arguments after it: `transfer (EXACTLY
    -- 100) recipient` as `transfer EXACTLY 100 recipient`, in which `EXACTLY`
    -- takes `100 recipient`. Every row then failed, whatever the exported
    -- function was, though the file runs under `l4 run`. A row leaves the file's
    -- #TRACEs out ("l4 batch leaves out a #TRACE"), so that each of them gives
    -- the answer it has in the file once printed is held in jl4-core-test
    -- (PrintRoundtripSpec).
    it "reads back a rule whose action has an EXACTLY or a constructor on an argument before the last" $ do
      Output code sout serr <- runL4 bin ["batch", batchActionArgsFixture, "--inputs", batchActionArgsInputs]
      let said = sout ++ "\n--- stderr ---\n" ++ serr
      code `shouldBe` ExitSuccess
      row <- case eitherDecode (BSL8.pack (concat (take 1 (reverse (lines sout))))) of
        Right v -> pure v
        Left e -> fail ("batch row is not JSON: " ++ e ++ "\n" ++ said)
      objField row "status" `shouldBe` Just (String "success")
      -- the exported function's answer is the row's only result
      let results = case objField row "output" of
            Just (Array v) -> [ r | item <- toList v, Just r <- [objField item "result"] ]
            _ -> []
      (results :: [Value]) `shouldBe` [Number 4]

    -- The checker names a call of a mixfix rule `_ added to _`, which nothing in
    -- the printed module defined, so one such call failed every row.
    it "runs a file that calls mixfix rules, its own and an imported one" $ do
      (code, said, rows) <- do
        Output c sout serr <- runL4 bin ["batch", batchMixfixFixture, "--inputs", batchMixfixInputs]
        pure (c, sout ++ "\n--- stderr ---\n" ++ serr, [ v | l <- lines sout, Right v <- [eitherDecode (BSL8.pack l)] ])
      unless (code == ExitSuccess) $ expectationFailure said
      let results = [ r | row <- rows, Just (Array v) <- [objField row "output"], item <- toList v, Just r <- [objField item "result"] ]
      map (`objField` "status") rows `shouldBe` [Just (String "success"), Just (String "success")]
      (results :: [Value]) `shouldBe` [Number 310, Number 31]

    -- Batch prints a module and parses it again per row, so this is a round trip
    -- of every rule in that file: rules under HENCE and LEST, in brackets, and
    -- several events. That each #TRACE gives the verdict `l4 run` gives once
    -- printed is held in jl4-core-test (PrintRoundtripSpec).
    it "reads back every rule of the deontic breach fixture" $ do
      let fixture = "examples/ok/deontic-breach-semantics.l4"
      Output code sout serr <- runL4 bin ["batch", fixture, "--inputs", breachInputsFixture]
      code `shouldBe` ExitSuccess
      row <- case eitherDecode (BSL8.pack (concat (take 1 (reverse (lines sout))))) of
        Right v -> pure v
        Left e -> fail ("batch row is not JSON: " ++ e ++ "\n" ++ sout ++ "\n" ++ serr)
      objField row "status" `shouldBe` Just (String "success")

    it "streams one NDJSON row per input (default format)" $ do
      Output code sout _ <- runL4 bin ["batch", batchEligFixture, "--inputs", batchDataJson]
      code `shouldBe` ExitSuccess
      nonBlankLines sout `shouldBe` 2
      sout `shouldSatisfy` ("\"status\":\"success\"" `isInfixOf`)

    it "reads a CSV cell for a NUMBER or BOOLEAN input as the number or boolean it spells" $ do
      -- If age/income stayed strings, JSONDECODE into NUMBER would fail and
      -- the rows would come back status=error; success proves the declared
      -- types were applied. (Every column here is declared, so this does not
      -- reach 'inferCsvCell'; the undeclared-column test below does.)
      Output code sout _ <-
        runL4 bin ["batch", batchEligFixture, "--inputs", batchDataCsv, "--format", "json"]
      code `shouldBe` ExitSuccess
      rows <- decodeArray sout
      length rows `shouldBe` 2
      let statuses = [ s | Object o <- rows
                         , Just (String s) <- [KeyMap.lookup (Key.fromString "status") o] ]
      statuses `shouldBe` ["success", "success"]

    it "reads a cases file that holds one object as one case" $ do
      -- Plain main answered a JSON object where it expected an array with
      -- "failed to parse inputs: ... expected Array, but encountered Object".
      Output code sout _ <- runL4 bin ["batch", batchEligFixture, "--inputs", batchSingleObjectJson]
      code `shouldBe` ExitSuccess
      nonBlankLines sout `shouldBe` 1
      sout `shouldSatisfy` ("\"status\":\"success\"" `isInfixOf`)

    it "emits a single JSON array with --format json" $ do
      Output code sout _ <-
        runL4 bin ["batch", batchEligFixture, "--inputs", batchDataJson, "--format", "json"]
      code `shouldBe` ExitSuccess
      rows <- decodeArray sout
      length rows `shouldBe` 2

    it "emits a CSV table with flattened input_* columns via --format csv" $ do
      Output code sout _ <-
        runL4 bin ["batch", batchEligFixture, "--inputs", batchDataJson, "--format", "csv"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("input_age" `isInfixOf`)
      sout `shouldSatisfy` ("status" `isInfixOf`)

    it "writes results to a file with --output" $ do
      tmp <- getTemporaryDirectory
      let outFile = tmp </> "l4-batch-out.json"
      Output code sout _ <-
        runL4 bin [ "batch", batchEligFixture, "--inputs", batchDataJson
                  , "--format", "json", "--output", outFile ]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` null                    -- nothing on stdout
      exists <- doesFileExist outFile
      exists `shouldBe` True
      contents <- readFile outFile
      rows <- decodeArray contents
      length rows `shouldBe` 2
      removeFile outFile

    it "stops at the first failing row by default (and exits non-zero)" $ do
      -- Row 2 has a non-numeric income; row 3 must NOT be processed.
      Output code sout _ <- runL4 bin ["batch", batchEligFixture, "--inputs", batchMixedJson]
      code `shouldSatisfy` (/= ExitSuccess)
      nonBlankLines sout `shouldBe` 2
      sout `shouldSatisfy` ("\"status\":\"error\"" `isInfixOf`)

    it "processes every row with --continue-on-error (still exits non-zero)" $ do
      Output code sout _ <-
        runL4 bin ["batch", batchEligFixture, "--inputs", batchMixedJson, "--continue-on-error"]
      code `shouldSatisfy` (/= ExitSuccess)
      nonBlankLines sout `shouldBe` 3

    it "validate-only reports schema mismatches without evaluating" $ do
      Output code sout _ <-
        runL4 bin [ "batch", batchEligFixture, "--inputs", batchMixedJson
                  , "--validate-only", "--continue-on-error" ]
      code `shouldSatisfy` (/= ExitSuccess)
      sout `shouldSatisfy` ("\"status\":\"invalid\"" `isInfixOf`)
      sout `shouldSatisfy` ("Type mismatch" `isInfixOf`)

    it "keeps an exponent-form CSV cell (1E5) for a STRING input as written, not a number" $ do
      -- A product/lot code like 1E5 is a valid JSON number (1e5 = 100000),
      -- but must survive as the string "1E5" against a STRING param rather
      -- than being coerced to 100000. (A STRING input is read by its declared
      -- type, so this does not reach 'inferCsvCell' either.)
      Output code sout _ <-
        runL4 bin ["batch", batchCodeFixture, "--inputs", batchExponentCsv]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("\"code\":\"1E5\"" `isInfixOf`)
      sout `shouldSatisfy` (not . ("100000" `isInfixOf`))

    -- The one place a CSV cell is still typed by how it looks ('inferCsvCell'):
    -- a column that no input declares, which the case echoes under `input`.
    -- The columns are `lot`, `flag` and `serial`; batchEligFixture declares
    -- none of them. The exponent form must stay text here too, because JSON's
    -- number grammar would otherwise turn the lot code 1E5 into 100000.
    it "types a CSV cell by how it looks when no input declares its column, and keeps 1E5 text" $ do
      Output code sout _ <-
        runL4 bin ["batch", batchEligFixture, "--inputs", batchUndeclaredColumnCsv, "--format", "json"]
      code `shouldBe` ExitSuccess
      rows <- decodeArray sout
      let cell k r = objField r "input" >>= (`objField` k)
      map (cell "lot")    rows `shouldBe` [Just (String "1E5"), Just (Number 123456)]
      map (cell "flag")   rows `shouldBe` [Just (Bool True), Just (Bool False)]
      -- 007 is not a JSON number, and a date is text
      map (cell "serial") rows `shouldBe` [Just (String "007"), Just (String "2026-10-13")]

    -- T3c (ruled, specs/todo/TYPICALLY-ONE-BEHAVIOUR-SPEC.md on unstable): a
    -- blank CSV cell is ABSENT, exactly like a column missing from the file, for
    -- every kind of input. Plain main answered an empty STRING cell with "" and
    -- a blank MAYBE STRING cell with JUST "", and an empty NUMBER cell with a
    -- decode error under status "success".
    describe "a blank CSV cell is absent, not null and not an empty string" $ do
      let blankRows args = do
            Output code sout _ <- runL4 bin (["batch"] <> args <> ["--continue-on-error"])
            pure ( code
                 , [ row | l <- map (filter (/= '\r')) (lines sout)
                         , Right row <- [eitherDecode (BSL8.pack l) :: Either String Value] ] )
          diagnosticsOf row = show (objField row "diagnostics")
          resultOfRow row = case objField row "output" of
            Just (Array outs) | (o : _) <- foldr (:) [] outs -> objField o "result"
            _ -> Nothing

      it "makes a required STRING input missing, and a MAYBE STRING input NOTHING" $ do
        (code, rows) <- blankRows [batchBlankFixture, "--inputs", batchBlankCsv]
        code `shouldSatisfy` (/= ExitSuccess)
        map (`objField` "status") rows
          `shouldBe` map (Just . String) ["error", "error", "success", "success", "success"]
        case rows of
          [empty, spaces, noNote, blankNote, note] -> do
            diagnosticsOf empty  `shouldSatisfy` ("Missing required field 'code'" `isInfixOf`)
            diagnosticsOf spaces `shouldSatisfy` ("Missing required field 'code'" `isInfixOf`)
            resultOfRow noNote    `shouldBe` Just (String "nothing")
            resultOfRow blankNote `shouldBe` Just (String "nothing")
            resultOfRow note      `shouldBe` Just (String "hello")
            -- the case as read leaves the blank cell out
            (objField noNote "input" >>= (`objField` "note")) `shouldBe` Nothing
            (objField empty "input" >>= (`objField` "code")) `shouldBe` Nothing
          other -> expectationFailure ("expected 5 rows, got " ++ show (length other))

      it "makes a required NUMBER input missing too" $ do
        (code, rows) <- blankRows [batchEligFixture, "--inputs", batchBlankIncomeCsv]
        code `shouldSatisfy` (/= ExitSuccess)
        map (`objField` "status") rows `shouldBe` map (Just . String) ["error", "error", "success"]
        map diagnosticsOf (take 2 rows) `shouldSatisfy` all ("Missing required field 'income'" `isInfixOf`)

      it "is reported by --validate-only as a missing field" $ do
        Output code sout _ <-
          runL4 bin ["batch", batchEligFixture, "--inputs", batchBlankIncomeCsv, "--validate-only", "--continue-on-error"]
        code `shouldSatisfy` (/= ExitSuccess)
        length (filter ("Missing required field: 'income'" `isInfixOf`) (lines sout)) `shouldBe` 2

    -- Ruled 2026-10-12: a blank CSV cell (empty, spaces only, or a quoted "")
    -- is absent, and `l4 batch` reads a CSV file with the reader that unstable
    -- has, not cassava's `decodeByName`, which drops every record that parses
    -- to one empty field. These are the shapes where the two readers differ.
    -- Each of the first four fails on the `decodeByName` reader.
    describe "the CSV reader" $ do
      let csvRowsOf args = do
            Output code sout _ <- runL4 bin (["batch"] <> args <> ["--continue-on-error"])
            pure ( code
                 , sout
                 , [ row | l <- map (filter (/= '\r')) (lines sout)
                         , Right row <- [eitherDecode (BSL8.pack l) :: Either String Value] ] )
          statusesOf = map (`objField` "status")
          diagnosticsOf row = show (objField row "diagnostics")
          inputOf row k = objField row "input" >>= (`objField` k)

      -- A line holding only `""` and a blank line both parse to one empty
      -- field, and `decodeByName` drops both: three rows in, two rows out, exit
      -- 0. The `""` row is a row whose one cell is empty, so absent (T3c), and
      -- the required input is missing.
      it "reads a one-column row whose only cell is \"\" as a row, with its input missing" $ do
        (code, _, rows) <- csvRowsOf [batchOneColFixture, "--inputs", batchOneColCsv]
        code `shouldSatisfy` (/= ExitSuccess)
        statusesOf rows `shouldBe` map (Just . String) ["success", "error", "success"]
        map (`inputOf` "name") rows `shouldBe` [Just (String "alice"), Nothing, Just (String "bob")]
        diagnosticsOf (rows !! 1) `shouldSatisfy` ("Missing required field 'name'" `isInfixOf`)

      -- An unquoted line of spaces is not a row, any more than a blank line is;
      -- `decodeByName` made it a row of one blank cell, so an error. Ruled by
      -- Meng on 2026-10-13 (legalese/l4-ide#653): to give an empty value in a
      -- one-column file, write `""`, which is a row whose cell is absent (the
      -- case above).
      it "does not read a line of spaces, or a blank line, as a row" $ do
        (code, _, rows) <- csvRowsOf [batchOneColFixture, "--inputs", batchOneColSpacesCsv]
        code `shouldBe` ExitSuccess
        statusesOf rows `shouldBe` map (Just . String) ["success", "success"]
        map (`inputOf` "name") rows `shouldBe` [Just (String "alice"), Just (String "bob")]

      -- Excel's "CSV UTF-8" export starts with a byte-order mark, which
      -- `decodeByName` left in the first column's name: the input `age` was then
      -- missing from every row.
      it "reads a CSV that starts with a UTF-8 byte-order mark" $ do
        (code, _, rows) <- csvRowsOf [batchEligFixture, "--inputs", batchBomCsv]
        code `shouldBe` ExitSuccess
        statusesOf rows `shouldBe` [Just (String "success")]
        map (`inputOf` "age") rows `shouldBe` [Just (Number 25)]

      -- Ruled by Meng on 2026-10-13 (legalese/l4-ide#653): a record with fewer
      -- or more cells than the header is refused, naming its line. A short
      -- record used to leave its last input missing, and a long one lost its
      -- extra cells and was a success. The line of a tab and a space is blank,
      -- so it is skipped and still counted.
      it "refuses a record whose cell count is not the header's, naming its line" $ do
        (code, sout, rows) <- csvRowsOf [batchEligFixture, "--inputs", batchRaggedCsv]
        code `shouldSatisfy` (/= ExitSuccess)
        statusesOf rows `shouldBe` map (Just . String) ["success", "error", "error"]
        -- the message says what the reader would otherwise have done, which on
        -- main is to leave the missing cell out (there are no defaults to take)
        let reason = ", so the row is refused: a cell missing from a short row would otherwise"
                     <> " be read as left out (NOTHING for a MAYBE input, a missing field for any"
                     <> " other), and a long row's extra cells would be dropped"
        sout `shouldSatisfy` (("Line 3 has 2 cells, but the header has 3" <> reason) `isInfixOf`)
        sout `shouldSatisfy` (("Line 5 has 4 cells, but the header has 3" <> reason) `isInfixOf`)
        Output vcode vout _ <-
          runL4 bin ["batch", batchEligFixture, "--inputs", batchRaggedCsv, "--validate-only", "--continue-on-error"]
        vcode `shouldSatisfy` (/= ExitSuccess)
        vout `shouldSatisfy` ("Line 3 has 2 cells" `isInfixOf`)

      -- Not a change: the new reader has to keep reading what cassava read. CRLF
      -- line ends are not part of a cell, and a quoted cell may hold a line break.
      -- The rule `echoCode` returns the cell, so the line break must also survive
      -- the generated wrapper, which needs the exact quoting this change adds
      -- (see the round-trip test further down).
      it "reads CRLF line ends, and a quoted cell holding a line break, as one row each" $ do
        (code, _, rows) <- csvRowsOf [batchCodeFixture, "--inputs", batchCrlfCsv]
        code `shouldBe` ExitSuccess
        map (`inputOf` "code") rows
          `shouldBe` [Just (String "plain"), Just (String "line one\nline two")]
        let resultOf row = case objField row "output" of
              Just (Array outs) | (o : _) <- foldr (:) [] outs -> objField o "result"
              _ -> Nothing
        map resultOf rows
          `shouldBe` [Just (String "plain"), Just (String "line one\nline two")]

    -- A CSV file that cannot be read stops the command before any case runs.
    -- It used to say only what the parser was called (`endOfInput`, `13: not
    -- enough input`); cassava's own reader, before `csvRows`, named the input
    -- it stopped at.
    it "names the line of a CSV file it cannot read" $ do
      Output code sout _ <- runL4 bin ["batch", batchCodeFixture, "--inputs", batchCsvBadQuote]
      code `shouldSatisfy` (/= ExitSuccess)
      -- the stray quote is on line 2, after `ab`
      sout `shouldSatisfy` ("line 2 of the CSV file is not valid CSV, near `\"c`" `isInfixOf`)
      sout `shouldNotSatisfy` ("endOfInput" `isInfixOf`)

    it "says that an empty CSV file is empty" $ do
      Output code sout _ <- runL4 bin ["batch", batchCodeFixture, "--inputs", batchCsvEmpty]
      code `shouldSatisfy` (/= ExitSuccess)
      sout `shouldSatisfy` ("the CSV file is empty" `isInfixOf`)
      sout `shouldNotSatisfy` ("not enough input" `isInfixOf`)

    -- A quote that opens a cell and is never closed. cassava's reader of a
    -- quoted cell takes everything to the end of the file and drops the last
    -- byte, taking it for the closing quote: `"abc` was the text `ab` with
    -- status success, and in the middle of a file the cell swallowed every row
    -- after it. Each is refused, at the line where the quote opens.
    describe "a quote that opens a CSV cell and is never closed" $ do
      let refusedAt n file = do
            Output code sout _ <- runL4 bin ["batch", batchCodeFixture, "--inputs", file]
            code `shouldSatisfy` (/= ExitSuccess)
            sout `shouldSatisfy` (("line " <> show (n :: Int) <> " of the CSV file is not valid CSV: a quote that opens a cell there is never closed") `isInfixOf`)
            -- and no row is run
            sout `shouldNotSatisfy` ("\"status\"" `isInfixOf`)

      it "is refused at the end of the file, naming the line" $ refusedAt 2 batchCsvOpenQuoteEof
      it "is refused in the middle of a file, rather than taking the rows after it" $ refusedAt 2 batchCsvOpenQuoteMid
      it "is refused in a file with Windows line ends" $ refusedAt 2 batchCsvOpenQuoteCrlf
      it "is refused when the last quote is half of a doubled one" $ refusedAt 2 batchCsvOpenQuoteDoubled
      it "is refused in the header" $ refusedAt 1 batchCsvOpenQuoteHeader

      -- The control: a cell that closes at the very end of the file, with no
      -- line end after it, is a cell, so the check cannot be refusing every
      -- file that ends in a quote.
      it "does not refuse a cell that closes at the end of the file" $ do
        Output code sout _ <- runL4 bin ["batch", batchCodeFixture, "--inputs", batchCsvQuoteClosesAtEof]
        code `shouldBe` ExitSuccess
        sout `shouldSatisfy` ("\"result\":\"abc\"" `isInfixOf`)

    it "keeps a line break inside a string literal as it is written" $ do
      -- batch runs the re-printed module; before smucclaw/l4-ide#1028 the newline came back
      -- followed by the body's indentation ("line\\n  next"), status success.
      Output code sout _ <- runL4 bin ["batch", batchLineBreakFixture, "--inputs", batchLineBreakJson]
      code `shouldBe` ExitSuccess
      case filter (not . all (`elem` (" \t\r" :: String))) (lines sout) of
        [broken, tabbed] -> do
          broken `shouldSatisfy` ("\"result\":\"line\\nnext\"" `isInfixOf`)
          tabbed `shouldSatisfy` ("\"result\":\"tab\\there\"" `isInfixOf`)
        rows -> expectationFailure ("expected 2 rows, got " ++ show (length rows) ++ ":\n" ++ sout)

    it "validate-only type-checks MAYBE primitive params" $ do
      -- premium is declared `A MAYBE NUMBER`; a BOOLEAN value must be flagged
      -- as a type mismatch. Before unwrapping MAYBE on the AST this silently
      -- passed as valid.
      Output code sout _ <-
        runL4 bin [ "batch", batchMaybeFixture, "--inputs", batchMaybeBadJson
                  , "--validate-only" ]
      code `shouldSatisfy` (/= ExitSuccess)
      sout `shouldSatisfy` ("\"status\":\"invalid\"" `isInfixOf`)
      sout `shouldSatisfy` ("Type mismatch for field 'premium'" `isInfixOf`)
      sout `shouldSatisfy` ("expected NUMBER" `isInfixOf`)

    -- Regression tests for the generated wrapper's string quoting.
    it "escapes payloads with backslashes, quotes and control chars (no lexer break)" $ do
      -- The payload holds a Windows path, embedded quotes, a newline, a tab,
      -- an apostrophe, braces and a percent sign. This pins the LOUD half of
      -- the escaping only: `echoFixed` ignores its payload, so a quote-only
      -- escaper fails here just because an unescaped `"` ends the wrapper's
      -- string literal early and the wrapper no longer lexes. A backslash, a
      -- tab or a line break does not break the lexing, and is pinned by the
      -- next test. (`l4 batch` runs no shell, so no shell metacharacter is
      -- involved.)
      env <- jsonEnvelope bin ["batch", batchEscapeFixture, "--inputs", batchEscapeInput]
      objField env "status" `shouldBe` Just (String "success")

    -- The silent half. With a quote-only escaper a backslash reaches the lexer
    -- unescaped, which reads it as the start of an escape of its own, so the
    -- rule is handed JSON that is not the JSON that was sent, and the row is
    -- still a success. Measured on plain main: `\u0041` (a backslash, then
    -- u0041) comes back as `A`, `\\n` (two backslashes and an n) as a
    -- backslash and an n, and a Windows path, a tab and a line break as null.
    -- `echoCode` returns its input, so a payload the wrapper changed shows as a
    -- result that is not the one sent.
    it "hands every payload to the rule and back unchanged: backslashes, tabs, line breaks, escape-looking text" $ do
      Output code sout _ <-
        runL4 bin ["batch", batchCodeFixture, "--inputs", batchEscapeRoundtripJson, "--continue-on-error"]
      let rows = [ row | l <- map (filter (/= '\r')) (lines sout)
                       , Right row <- [eitherDecode (BSL8.pack l) :: Either String Value] ]
          sent = [ objField r "input" >>= (`objField` "code") | r <- rows ]
          result r = case objField r "output" of
            Just (Array outs) | (o : _) <- foldr (:) [] outs -> objField o "result"
            _ -> Nothing
      code `shouldBe` ExitSuccess
      map (`objField` "status") rows `shouldBe` replicate 6 (Just (String "success"))
      sent `shouldBe` map (Just . String . T.pack)
        [ "C:\\Users\\x", "back\\slash", "tab\there", "line\nbreak", "\\u0041", "\\\\n" ]
      map result rows `shouldBe` sent

    -- The same, for a CSV file, where the values arrive as cells. Each cell is
    -- `echoCode`'s input and so must be its answer, and each is its own example,
    -- so a failure names the cell. On the hand-rolled escaper the double quote
    -- fails to lex, and the backslash, the trailing backslash, the tab, the line
    -- break and the carriage return come back as null, and the escape-looking
    -- text as a different string, every one under status success; the plain
    -- text, the non-ASCII letter and the apostrophe case are the controls that
    -- pass there.
    describe "hands a CSV cell to the rule and back unchanged" $ do
      let cells :: [(String, String)]
          cells = [ ("plain text", "plain"), ("a double quote", "say \"hi\""), ("a backslash", "C:\\Users\\x")
                  , ("a trailing backslash", "trailing\\"), ("a tab", "tab\there")
                  , ("a line break", "line one\nline two"), ("a carriage return", "cr\rhere")
                  , ("a non-ASCII letter", "caf\233"), ("text that looks like an escape", "\\u0041")
                  , ("two backslashes and an n", "\\\\n"), ("an apostrophe, braces and a percent sign", "it's {braced} 100%") ]
          resultOf row = case objField row "output" of
            Just (Array outs) | (o : _) <- foldr (:) [] outs -> objField o "result"
            _ -> Nothing
      beforeAll
        (do Output code sout _ <-
              runL4 bin ["batch", batchCodeFixture, "--inputs", batchEscapeCellsCsv, "--continue-on-error"]
            pure ( code
                 , [ row | l <- lines sout
                         , Right row <- [eitherDecode (BSL8.fromStrict (TE.encodeUtf8 (T.pack (filter (/= '\r') l)))) :: Either String Value] ] )) do
        it "reads one row per cell, and exits 0" \(code, rows) -> do
          length rows `shouldBe` length cells
          code `shouldBe` ExitSuccess
        forM_ (zip [0 ..] cells) \(i, (name, expected)) ->
          it ("keeps " <> name) \(_, rows) ->
            case drop i rows of
              row : _ ->
                (objField row "status", resultOf row)
                  `shouldBe` (Just (String "success"), Just (String (T.pack expected)))
              [] -> expectationFailure "no row for this cell"

    -- A value is read by the type its input declares. Main's `coerceInputTypes`
    -- (f6ebc282e) did that; #47's `inferCsvCell` types a CSV cell by how it
    -- looks and knows nothing of JSON or YAML, so each of these answered with
    -- status "error" without the declared-type step.
    describe "reads a value by the type its input declares" $ do
      let rowsOf args = do
            Output code sout _ <- runL4 bin (["batch"] <> args <> ["--continue-on-error"])
            pure ( code
                 , sout
                 , [ row | l <- map (filter (/= '\r')) (lines sout)
                         , Right row <- [eitherDecode (BSL8.pack l) :: Either String Value] ] )
          resultOf row = case objField row "output" of
            Just (Array outs) | (o : _) <- foldr (:) [] outs -> objField o "result"
            _ -> Nothing
          statusAndResult row = (objField row "status", resultOf row)
          succeeded r = (Just (String "success"), Just r)

      it "reads text for a NUMBER or BOOLEAN input as a number or a boolean, in JSON" $ do
        (code, sout, rows) <- rowsOf [batchEligFixture, "--inputs", batchDeclaredStringsJson]
        code `shouldBe` ExitSuccess
        map statusAndResult rows `shouldBe` [succeeded (Bool True), succeeded (Bool False)]
        -- the line shows the case as the inputs declare it
        sout `shouldSatisfy` ("\"age\":25" `isInfixOf`)

      it "reads text for a NUMBER or BOOLEAN input as a number or a boolean, in YAML" $ do
        (code, _, rows) <- rowsOf [batchEligFixture, "--inputs", batchDeclaredStringsYaml]
        code `shouldBe` ExitSuccess
        map statusAndResult rows `shouldBe` [succeeded (Bool True), succeeded (Bool False)]

      it "validates a case that sends text for a NUMBER or BOOLEAN input" $ do
        Output code sout _ <-
          runL4 bin ["batch", batchEligFixture, "--inputs", batchDeclaredStringsJson, "--validate-only"]
        code `shouldBe` ExitSuccess
        sout `shouldNotSatisfy` ("\"status\":\"invalid\"" `isInfixOf`)

      it "keeps a CSV cell for a STRING input as the text written" $ do
        -- 123456 and 1.50 used to arrive as numbers and be refused; 018956 and
        -- 1e3 already stayed text
        (code, _, rows) <- rowsOf [batchCodeFixture, "--inputs", batchDeclaredStringCellsCsv]
        code `shouldBe` ExitSuccess
        map statusAndResult rows
          `shouldBe` map (succeeded . String) ["123456", "018956", "1.50", "1e3"]

      -- JSON and YAML carry their own types, so a number sent for a STRING
      -- input is an error.
      it "still refuses a JSON number for a STRING input" $ do
        (code, _, rows) <- rowsOf [batchCodeFixture, "--inputs", batchDeclaredNumberForStringJson]
        code `shouldSatisfy` (/= ExitSuccess)
        map (`objField` "status") rows `shouldBe` [Just (String "error")]

      it "leaves text that is not a number alone, so the error names the value" $ do
        -- `age` is readable and `income` is not. The error is about `lots`.
        (code, _, rows) <- rowsOf [batchEligFixture, "--inputs", batchDeclaredBadNumberJson]
        code `shouldSatisfy` (/= ExitSuccess)
        case rows of
          [row] -> do
            objField row "status" `shouldBe` Just (String "error")
            let diagnostics = show (objField row "diagnostics")
            diagnostics `shouldSatisfy` ("lots" `isInfixOf`)
            diagnostics `shouldNotSatisfy` ("25" `isInfixOf`)
          other -> expectationFailure ("expected 1 row, got " ++ show (length other))

      -- Only a NUMBER or a BOOLEAN reads a CSV cell as anything but its text.
      -- A choice named `True`, or a DATE written without dashes, was typed by
      -- how it looks and then refused: `True` became JSON true ("Could not
      -- decode true as Answer"), and 20261013 a number.
      let declaredTextRows entry csv = rowsOf [batchDeclaredText, "-e", entry, "--inputs", csv]
      it "reads a CSV cell for a choice input as the name written" $ do
        (code, _, rows) <- declaredTextRows "echo answer" batchDeclaredTextAnswers
        code `shouldBe` ExitSuccess
        map statusAndResult rows `shouldBe` map (succeeded . String) ["yes", "no", "dunno"]

      it "reads a CSV cell for a MAYBE choice input as the name written, and a blank one as left out" $ do
        -- the second row is a quoted "", a cell that is blank (T3c)
        (code, _, rows) <- declaredTextRows "echo optional answer" batchDeclaredTextOptional
        code `shouldBe` ExitSuccess
        map statusAndResult rows `shouldBe` map (succeeded . String) ["yes", "none", "dunno"]

      it "reads a CSV cell for a DATE input as text, so a bad date is reported as one" $ do
        (code, _, rows) <- declaredTextRows "echo date" batchDeclaredTextDates
        code `shouldSatisfy` (/= ExitSuccess)
        case rows of
          [good, bad] -> do
            statusAndResult good `shouldBe` succeeded (String "2026-10-13")
            objField bad "status" `shouldBe` Just (String "error")
            show (objField bad "diagnostics") `shouldSatisfy` ("Could not parse date string '20261013'" `isInfixOf`)
          other -> expectationFailure ("expected 2 rows, got " ++ show (length other))

      -- Not a regression test: it passes on a build that types every cell by
      -- its look. It pins the way a synonym is still read as what it stands for.
      it "still reads a CSV cell for a synonym of NUMBER or BOOLEAN as one" $ do
        (code, _, rows) <- declaredTextRows "echo year" batchDeclaredTextSynonyms
        code `shouldBe` ExitSuccess
        map statusAndResult rows `shouldBe` [succeeded (Number 2026)]

      -- A MAYBE input is read by the type it wraps, so "25" is 25 for a MAYBE
      -- NUMBER. Plain main answered it with a decode error (an object holding
      -- the message) under status "success"; nothing tested the new reading.
      it "reads text for a MAYBE NUMBER input as the number it spells, and refuses text that is not one" $ do
        (code, _, rows) <- rowsOf [batchMaybeFixture, "--inputs", batchMaybeTextJson]
        code `shouldSatisfy` (/= ExitSuccess)
        map (`objField` "status") rows `shouldBe` map (Just . String) ["success", "error", "success"]
        case rows of
          [text, notANumber, number] -> do
            resultOf text   `shouldBe` Just (Number 25)
            resultOf number `shouldBe` Just (Number 25)
            show (objField notANumber "diagnostics") `shouldSatisfy` ("abc" `isInfixOf`)
          other -> expectationFailure ("expected 3 rows, got " ++ show (length other))

      -- An EITHER input is read only as {"LEFT": [v]} or {"RIGHT": [v]} (card
      -- J3, option B). A bare value reached the rule without its side, so the
      -- CONSIDER fell through to its OTHERWISE: the claim of 2000 answered 50
      -- (review of #779, 2026-11-17). An input is refused by name; a record's
      -- field by JSONDECODE, which names the form.
      it "refuses an EITHER input that is not {\"LEFT\": [v]} or {\"RIGHT\": [v]}, at the top and in a record" $ do
        let diagnosed want row = show (objField row "diagnostics") `shouldSatisfy` (want `isInfixOf`)
        (code, _, rows) <- rowsOf [batchEitherFixture, "--inputs", batchEitherJson]
        code `shouldSatisfy` (/= ExitSuccess)
        map (`objField` "status") rows `shouldBe` map (Just . String) ["error", "success", "success", "error", "error"]
        case rows of
          [bare, right, left, both, noArray] -> do
            resultOf bare `shouldBe` Nothing
            resultOf right `shouldBe` Just (Number 100)
            resultOf left `shouldBe` Just (Number 50)
            forM_ [bare, both, noArray] (diagnosed "Field 'the claim': an EITHER is written {")
          other -> expectationFailure ("expected 5 rows, got " ++ show (length other))
        (code', _, boxed) <- rowsOf [batchEitherFixture, "-e", "boxed fee", "--inputs", batchEitherBoxedJson]
        code' `shouldSatisfy` (/= ExitSuccess)
        map statusAndResult (drop 1 boxed) `shouldBe` [succeeded (Number 100)]
        forM_ (take 1 boxed) (diagnosed "Expected an EITHER written")
        (_, _, validated) <- rowsOf [batchEitherFixture, "--inputs", batchEitherJson, "--validate-only"]
        map (`objField` "status") validated `shouldBe` map (Just . String) ["invalid", "valid", "valid", "invalid", "invalid"]

      -- --validate-only used to look at the top of each input only, so a
      -- mistake inside a record, a list or a choice, or a wrong date, was
      -- `valid` and then refused when the case was run.
      describe "--validate-only calls a case valid when a run can read it" $ do
        let statuses rows = [ st | row <- rows, Just (String st) <- [objField row "status"] ]
            validated args = rowsOf ([batchFactsFixture] <> args <> ["--validate-only"])

        it "looks inside a record, and says what the run says" $ do
          (code, _, rows) <- validated ["--inputs", batchFactsJson]
          code `shouldSatisfy` (/= ExitSuccess)
          statuses rows `shouldBe` ["invalid", "invalid", "invalid", "valid", "invalid"]
          [ e | row <- rows, Just e <- [objField row "errors"] ] `shouldBe` map (toJSON . map (id :: String -> String))
            [ ["Missing required field 'amount' in JSON object"]
            , ["Missing required field 'flag' in JSON object"]
            , ["Expected JSON number but got: \"four\""]
            , []
            , ["Missing required field: 'plan'"] ]

        it "agrees with a run on lists, dates, choices and a type with a parameter" $ do
          let args = ["-e", "dues of", "--inputs", batchFactsMembersJson]
          (_, _, rows) <- validated args
          (_, _, ran)  <- rowsOf (batchFactsFixture : args)
          statuses rows `shouldBe` (replicate 2 "valid" <> replicate 6 "invalid")
          statuses ran `shouldBe` (replicate 2 "success" <> replicate 6 "error")

        it "does not run the rule, so a case on which the rule fails is valid" $ do
          let args = ["-e", "share", "--inputs", batchFactsShareJson]
          (_, _, rows) <- validated args
          (_, _, ran)  <- rowsOf (batchFactsFixture : args)
          statuses rows `shouldBe` ["valid", "valid", "invalid"]
          statuses ran `shouldBe` ["error", "success", "error"]

      -- A constructor that carries data is read as {"Card": {its fields}}, and
      -- one that carries none as its name (card J1, option A; HATBOX, Meng,
      -- 2026-11-18). Both forms used to reach the rule without their fields, so
      -- that no WHEN matched them (review of #779, 2026-11-17).
      it "reads a constructor that carries data as {\"Card\": {its fields}}, and refuses its bare name" $ do
        (code, _, rows) <- rowsOf [batchTaggedFixture, "--inputs", batchTaggedJson]
        code `shouldSatisfy` (/= ExitSuccess)
        map (`objField` "status") rows `shouldBe` map (Just . String) ["success", "success", "error", "error"]
        case rows of
          [cash, card, bare, malformed] -> do
            resultOf cash `shouldBe` Just (Number 0)
            resultOf card `shouldBe` Just (Number 2)
            show (objField bare "diagnostics") `shouldSatisfy` ("The constructor `Card` carries fields" `isInfixOf`)
            show (objField malformed "diagnostics") `shouldSatisfy` ("Expected a `Payment` written as the name of a constructor" `isInfixOf`)
          other -> expectationFailure ("expected 4 rows, got " ++ show (length other))

      -- A type whose only constructor is named like it is read as a record,
      -- its fields alone, as the schemas publish it (review of #779,
      -- 2026-11-19); the tagged form is refused.
      it "reads a type whose only constructor is named like it as a record" $ do
        (code, _, rows) <- rowsOf [batchRecordLikeFixture, "--inputs", batchRecordLikeJson]
        code `shouldSatisfy` (/= ExitSuccess)
        map (`objField` "status") rows `shouldBe` map (Just . String) ["success", "error"]
        case rows of
          [fields, tagged] -> do
            resultOf fields `shouldBe` Just (Number 40)
            show (objField tagged "diagnostics") `shouldSatisfy` ("Missing required field 'amount'" `isInfixOf`)
          other -> expectationFailure ("expected 2 rows, got " ++ show (length other))

      -- A type whose only constructor is named like it and carries no fields is
      -- read as its name, the form the schemas publish, and as {} (assumed, not
      -- ruled; review of #779, 2026-11-19).
      it "reads a fieldless type named like its constructor as its name, and as {}" $ do
        (_, _, rows) <- rowsOf [batchUnitFixture, "--inputs", batchUnitJson]
        map (`objField` "status") rows `shouldBe` map (Just . String) ["success", "success", "error"]
        map resultOf (take 2 rows) `shouldBe` [Just (Number 1), Just (Number 1)]

      -- A type that takes a type is read with what it is given in place of its
      -- parameters, in the form the schemas publish: each of these decoded to
      -- NOTHING, and the wrapper's input record did not parse with a second
      -- input after such a type (review of #779, 2026-11-20).
      -- A result is written as the service answers it: a constructor that
      -- carries data with its fields' names, which is the form an input of its
      -- type is read in, so a result can be sent back. It was written
      -- positionally, {"Injury": [3]}, which no reader takes (review of #779,
      -- 2026-11-20).
      it "writes a constructor that carries data with its fields' names, and reads it back" $ do
        (_, _, out) <- rowsOf [batchTaggedResultFixture, "--inputs", batchTaggedResultJson]
        let object = Aeson.object
            (.=) :: Aeson.ToJSON v => Key.Key -> v -> (Key.Key, Value)
            (.=) = (Aeson..=)
            injury = object ["Injury" .= object ["days off work" .= (3 :: Int)]]
        map resultOf out `shouldBe` [Just injury, Just (String "Holiday")]
        (_, _, back) <- rowsOf [batchTaggedResultFixture, "-e", "days of", "--inputs", batchTaggedResultBackJson]
        map resultOf back `shouldBe` [Just (Number 3), Just (Number 0)]
        (_, _, shapes) <- rowsOf [batchTaggedResultFixture, "-e", "shapes", "--inputs", batchTaggedResultJson]
        take 1 (map resultOf shapes) `shouldBe`
          [ Just (toJSON
              [ object ["LEFT" .= [object ["Pair" .= object ["left" .= (3 :: Int), "right" .= (3 :: Int)]]]]
              , object ["RIGHT" .= [injury]]
              , object ["RIGHT" .= [Null]]
              ]) ]

      it "reads a type that takes a type, as the schemas publish it" $ do
        (code, _, rows) <- rowsOf [batchTypeParamsFixture, "--inputs", batchTypeParamsJson]
        code `shouldSatisfy` (/= ExitSuccess)
        map (`objField` "status") rows `shouldBe` map (Just . String) ["success", "success", "error"]
        map resultOf (take 2 rows) `shouldBe` [Just (Number 115), Just (Number 5)]
        case drop 2 rows of
          [tagged] -> show (objField tagged "diagnostics") `shouldSatisfy` ("Missing required field 'amount'" `isInfixOf`)
          other -> expectationFailure ("expected 3 rows, got " ++ show (length other + 2))

      -- An enumeration is read as the name of one of its constructors, and
      -- anything else is refused, in an input and in a record's field: a name
      -- it does not have, a number and a boolean reached the rule as they
      -- stood, and the rule, which ends in OTHERWISE, answered each 2 (review
      -- of #779, 2026-11-21).
      it "refuses a value of an enumeration that is not one of its names" $ do
        forM_ ["who pays", "lease payer"] \entry -> do
          (code, _, rows) <- rowsOf [batchEnumerationFixture, "-e", entry, "--inputs", batchEnumerationJson]
          code `shouldSatisfy` (/= ExitSuccess)
          map (`objField` "status") rows `shouldBe` map (Just . String) ["success", "success", "error", "error", "error"]
          map resultOf (take 2 rows) `shouldBe` [Just (Number 1), Just (Number 2)]
          forM_ (zip ["\\\"Lodger\\\"", "5", "true"] (drop 2 rows)) \(given, row) ->
            show (objField row "diagnostics") `shouldSatisfy`
              (("Expected a `Party` written as one of the strings \\\"Landlord\\\", \\\"Tenant\\\", the names of its constructors, but got: " <> given) `isInfixOf`)

      -- An input declared through a synonym is the type the synonym stands for
      -- (DECLARE Year IS A NUMBER), and --validate-only has to judge it so:
      -- it used to look at the name `Year` and judge nothing, so text that is
      -- no number, or a number for a flag, was `valid` and then refused when
      -- the case was run. The plain exports in the fixture are the control.
      describe "an input declared through a synonym" $ do
        let run extra entry file = rowsOf ([batchSynonym, "-e", entry, "--inputs", file] <> extra)
            -- one word for how a case went, run or validated
            outcome row = case objField row "status" of
              Just (String st) | st `elem` ["success", "valid"] -> "accepted"
              _                                                  -> "refused" :: String
            shape row = (outcome row, objField row "diagnostics", objField row "errors")

        it "refuses text that is no number, as for a NUMBER, in JSON and in CSV" $ do
          forM_ [batchSynonymYearJson, batchSynonymYearCsv] \file -> do
            (_, _, plain)   <- run [] "plain number" file
            (_, _, through) <- run [] "next year" file
            map shape through `shouldBe` map shape plain
            -- and the first row, the text `abc`, is the one refused, with the
            -- message the plain NUMBER gets
            take 1 (map outcome through) `shouldBe` ["refused"]
            show (map (`objField` "diagnostics") (take 1 through)) `shouldSatisfy` ("Expected JSON number but got: \\\"abc\\\"" `isInfixOf`)

        it "refuses text that is no boolean, and a number, as for a BOOLEAN, in JSON and in CSV" $ do
          forM_ [batchSynonymFlagJson, batchSynonymFlagCsv] \file -> do
            (_, _, plain)   <- run [] "plain flag" file
            (_, _, through) <- run [] "flip flag" file
            map shape through `shouldBe` map shape plain
            take 1 (map outcome through) `shouldBe` ["refused"]

        it "judges a synonym's value under --validate-only as it judges the plain type's" $ do
          forM_ [ ("next year", "plain number", batchSynonymYearJson)
                , ("flip flag", "plain flag", batchSynonymFlagJson) ] \(entry, control, file) -> do
            (_, _, plain)   <- run ["--validate-only"] control file
            (_, _, through) <- run ["--validate-only"] entry file
            map shape through `shouldBe` map shape plain
            -- the mismatch is named, as for the plain type
            show (map (`objField` "errors") through) `shouldSatisfy` ("Type mismatch for field" `isInfixOf`)

        it "validates what it would run: a case is valid exactly when it is accepted" $ do
          forM_ [ ("next year", batchSynonymYearJson), ("flip flag", batchSynonymFlagJson)
                , ("maybe year", batchSynonymYearJson), ("year maybe", batchSynonymYearJson) ]
            \(entry, file) -> do
              (_, _, validated) <- run ["--validate-only"] entry file
              (_, _, ran)       <- run [] entry file
              (entry, map outcome validated) `shouldBe` (entry, map outcome ran)

  -- A step of a trace is printed as source, and a string literal in source is
  -- spelled with escapes: a line break as \n, a tab as \t. #595 made the printer
  -- do that so that `l4 batch` keeps a string that holds a line break; it also
  -- changed every other surface that prints a step: the trace `l4 trace`
  -- reports, and the `exampleCode` of the jl4-service reasoning tree (pinned in
  -- jl4-service-test). Before it, a step broke across lines inside the literal.
  -- The VALUE a trace ends in is not source and keeps its line break. `l4 run`
  -- prints no trace steps on main ("no trace captured"), so it is not pinned.
  -- Ruled 2026-10-12: printed string literals stay escaped on every surface,
  -- and every surface it reaches is listed in the PR body.
  describe "a string literal in a trace step" $ do
    it "is spelled as source in the trace `l4 trace` reports" $ do
      Output code _ serr <- runL4 bin ["trace", evalTraceLineBreakFixture]
      code `shouldBe` ExitSuccess
      let err = map (filter (/= '\r')) (lines serr)
          escapedStep = "IF (x GREATER THAN 0) THEN \"line\\nnext\" ELSE \"tab\\there\""
      err `shouldSatisfy` any (escapedStep `isInfixOf`)
      -- no step ends inside a literal
      err `shouldNotSatisfy` any ("THEN \"line" `isSuffixOf`)

  describe "l4 trace (output path safety)" $ do
    it "never runs a shell for the output path, so metacharacters can't inject" $ do
      -- Render into a directory whose *name* would execute `touch <sentinel>`
      -- if the path were ever handed to a shell. With a direct `proc` call it
      -- is just a literal (if unusual) directory name. The sentinel must not
      -- appear regardless of whether Graphviz's `dot` is installed.
      -- The sentinel is relative, run from a scratch directory: an absolute
      -- Windows path would put a drive colon into the directory name.
      tmp <- getTemporaryDirectory
      let work     = tmp </> "l4-trace-injection"
          sentinel = "l4-trace-injection-sentinel"
          evilDir  = "l4trace$(touch " ++ sentinel ++ ").d"
      removePathForcibly work
      createDirectoryIfMissing True (work </> evilDir)
      fixture <- makeAbsolute evalTraceFixture
      _ <- runL4In (Just work) Nothing bin
        ["trace", fixture, "--format", "png", "--output-dir", evilDir]
      ranShell <- doesFileExist (work </> sentinel)
      removePathForcibly work
      ranShell `shouldBe` False

    it "writes trace output into a directory whose path contains a space" $ do
      -- The `.dot` branch needs no external tools; it exercises the same
      -- outDir path-join the png/svg branches feed to `dot`, proving spaces
      -- survive instead of being word-split.
      tmp <- getTemporaryDirectory
      let outDir = tmp </> "l4 trace out"   -- note the space
      removePathForcibly outDir
      Output code _ _ <- runL4 bin ["trace", evalTraceFixture, "--format", "dot", "--output-dir", outDir]
      code `shouldBe` ExitSuccess
      wrote <- doesFileExist (outDir </> "evaltrace-eval1.dot")
      removePathForcibly outDir
      wrote `shouldBe` True

    it "runs no shell for --output-dir, and renders or fails with a diagnostic" $ do
      -- `;` ends a shell command, so this name, handed to a shell, runs
      -- `touch PWNED` in the working directory. The marker is relative, so
      -- unlike the case above the name has no drive colon and no separator,
      -- and is a legal directory on Windows as well.
      tmp <- getTemporaryDirectory
      let work    = tmp </> "l4-trace-metachar"
          evilDir = "o;touch PWNED;x"
      removePathForcibly work
      createDirectoryIfMissing True work
      fixture <- makeAbsolute evalTraceFixture
      Output code _ serr <- runL4In (Just work) Nothing bin
        ["trace", fixture, "--format", "png", "--output-dir", evilDir]
      ranShell <- doesFileExist (work </> "PWNED")
      rendered <- doesFileExist (work </> evilDir </> "evaltrace-eval1.png")
      removePathForcibly work
      ranShell `shouldBe` False
      case code of
        ExitSuccess   -> rendered `shouldBe` True
        ExitFailure _ -> serr `shouldSatisfy` ("Error: " `isInfixOf`)

    it "hands dot an output dir beginning with '-' as a path, not an option" $ do
      -- dot reads any argument starting with `-` as an option, and has no
      -- `--` to stop that. Given `-out/evaltrace-eval1.dot` it reads
      -- `-o ut/...`, takes the graph from stdin instead, and exits 0 having
      -- written nothing, so `l4 trace` reported an empty SVG as generated.
      -- Only a real `dot` shows this, so without one the test is pending.
      mDot <- findExecutable "dot"
      case mDot of
        Nothing -> pendingWith "Graphviz `dot` is not on PATH"
        Just _ -> do
          tmp <- getTemporaryDirectory
          let work    = tmp </> "l4-trace-dash-path"
              svgFile = work </> "-out" </> "evaltrace-eval1.svg"
          removePathForcibly work
          createDirectoryIfMissing True work
          fixture <- makeAbsolute evalTraceFixture
          Output code _ _ <- runL4In (Just work) Nothing bin
            ["trace", fixture, "--format", "svg", "--output-dir=-out"]
          wrote <- doesFileExist svgFile
          svg <- if wrote
            then T.unpack . TE.decodeUtf8Lenient <$> BS.readFile svgFile
            else pure ""
          removePathForcibly work
          code `shouldBe` ExitSuccess
          svg `shouldSatisfy` ("<svg" `isInfixOf`)

  -- `l4 batch` re-prints the module and evaluates the printed text, so these
  -- check the printer's brackets as much as batch. Each operand nests inside an
  -- AND, and each expected answer is the fixture's own #EVAL under `l4 run`.
  -- With the printer as it was, batch answered `true` to every one of them,
  -- with "status":"success" and no diagnostic.
  describe "l4 batch keeps the grouping the rule wrote" $ do
    let bracket = fixtureDir </> "batch-bracket.l4"
        rows f  = fixtureDir </> ("batch-bracket-" ++ f ++ ".json")
    it "brackets an OR inside an AND" $
      batchAnswer bin bracket (rows "tff") "or under and" `shouldReturn` Bool False
    it "brackets a NOT inside an AND" $
      batchAnswer bin bracket (rows "tff") "not under and" `shouldReturn` Bool False
    it "brackets an IMPLIES inside an AND" $
      batchAnswer bin bracket (rows "fff") "implies under and" `shouldReturn` Bool False
    it "brackets an IF inside an AND" $
      batchAnswer bin bracket (rows "ttf") "if under and" `shouldReturn` Bool False
    it "brackets a function call inside an AND" $
      batchAnswer bin bracket (rows "fff") "call under and" `shouldReturn` Bool False

  -- `l4 batch` re-prints the module and evaluates the printed text, so these
  -- check the printer as much as batch. Each expected value is what `l4 run`
  -- gives on the fixture's own #EVAL. On build 90 the first three returned the
  -- opposite answer with "status":"success", and the division failed to
  -- re-parse (`a DIVIDED b`).
  describe "l4 batch agrees with l4 run" $ do
    let grouping = fixtureDir </> "batch-grouping.l4"
        rows f   = fixtureDir </> ("batch-grouping-" ++ f ++ ".json")
    it "keeps the brackets on an OR inside an AND" $
      batchAnswer bin grouping (rows "tff") "or under and" `shouldReturn` Bool False
    it "keeps the brackets on a NOT inside an OR" $
      batchAnswer bin grouping (rows "ttf") "not under or" `shouldReturn` Bool True
    it "keeps the brackets on an IMPLIES inside an AND" $
      batchAnswer bin grouping (rows "fff") "implies under and" `shouldReturn` Bool False
    it "evaluates an exported division" $
      batchAnswer bin (fixtureDir </> "batch-division.l4") (fixtureDir </> "batch-division.json") "divided"
        `shouldReturn` Number 2

  -- `l4 batch` re-prints the module and evaluates the printed text, so a number
  -- literal has to print as the number it is. Printed through a Double, the
  -- literal 0.1234567890123456789 comes back as 0.12345678901234568 and the rule
  -- that matches it answers "long" with "status":"success" and no diagnostic.
  -- The expected answer is the fixture's own #EVAL under `l4 run`.
  describe "l4 batch prints a number literal exactly" $
    it "keeps a decimal literal of nineteen digits" $
      batchAnswer bin (fixtureDir </> "batch-decimal.l4") (fixtureDir </> "batch-decimal.json") "probe"
        `shouldReturn` String "other"

  -- `l4 batch` runs the export for each case, as the service does, and leaves
  -- out the module's directives, #TRACE among them. The fixture's trace fails,
  -- a division by zero: a batch that ran it would give the trace's result ahead
  -- of the export's, and "status":"error" and exit 1 for every case. The
  -- expected answer is the fixture's own #EVAL under `l4 run`, alone.
  describe "l4 batch leaves out a #TRACE" $
    it "answers with the export's result only, whatever the trace gives" $
      batchResults bin (fixtureDir </> "batch-trace.l4") (fixtureDir </> "batch-trace.json") "doubled"
        `shouldReturn` [Number 42]

  -- `l4 batch` re-prints the module and checks the printed text. A lambda
  -- whose input has no written type, `GIVEN x YIELD x`, is given a type
  -- variable by the checker, and a printer that wrote it out as `GIVEN x IS x5`
  -- made the text fail the check: there is no x5. The expected answer is the
  -- fixture's own #EVAL under `l4 run`.
  describe "l4 batch keeps a lambda whose input has no written type" $
    it "answers instead of refusing the printed module" $
      batchAnswer bin (fixtureDir </> "batch-untyped-lambda.l4") (fixtureDir </> "batch-untyped-lambda.json") "passed through"
        `shouldReturn` Number 42

  -- `l4 batch` re-prints the module and evaluates the printed text, so a BRANCH
  -- inside an AND has to print as source that parses. The expected answer is the
  -- fixture's own: x is 2 and b is true, so the BRANCH is TRUE and so is the AND.
  describe "l4 batch keeps a BRANCH inside an AND" $
    it "answers instead of refusing the printed module" $
      batchAnswer bin (fixtureDir </> "batch-branch-under-and.l4") (fixtureDir </> "batch-branch-under-and.json") "ok"
        `shouldReturn` Bool True

  -- The same, for the other places a BRANCH can stand. One BRANCH anywhere in a
  -- module has to print as source that parses, or no export of it runs, so each
  -- export here puts one in a different place; the expected answers are the
  -- fixture's own #EVAL lines under `l4 run`, for x = 7.
  describe "l4 batch keeps a BRANCH wherever it stands" $ do
    let contexts = fixtureDir </> "batch-branch-contexts.l4"
        row      = fixtureDir </> "batch-branch-contexts.json"
    it "prints a BRANCH that is the whole body of a rule" $
      batchAnswer bin contexts row "branch as body" `shouldReturn` Number 20
    it "prints a BRANCH inside the OTHERWISE of another" $
      batchAnswer bin contexts row "branch in otherwise" `shouldReturn` Number 20
    it "prints arm conditions that are conjunctions and disjunctions" $
      batchAnswer bin contexts row "branch arm conditions" `shouldReturn` Number 20
    it "prints a BRANCH that is an arithmetic operand" $
      batchAnswer bin contexts row "branch in sum" `shouldReturn` Number 21
    it "prints a BRANCH that is the argument of a call" $
      batchAnswer bin contexts row "branch in call" `shouldReturn` Number 21
    it "prints a BRANCH that is the condition of an IF" $
      batchAnswer bin contexts row "branch in if" `shouldReturn` Number 1

  -- A named call with several arguments jams the same way a BRANCH does inside
  -- an AND or an OR: a layout that breaks lines is flattened by the group the
  -- connective opens, and the printed module has to survive that. `first only`
  -- is not symmetric in its arguments, so an argument that lost its name, or
  -- swapped with its neighbour, would change the answer: x is 2 and b is true,
  -- and each expected answer is the fixture's own #EVAL under `l4 run`.
  describe "l4 batch keeps a named call with several arguments inside an AND or an OR" $ do
    let named = fixtureDir </> "batch-with-under-and.l4"
        row   = fixtureDir </> "batch-with-under-and.json"
    it "prints two arguments inside an AND" $
      batchAnswer bin named row "with under and" `shouldReturn` Bool True
    it "prints two arguments, written in the other order, inside an OR" $
      batchAnswer bin named row "with under or" `shouldReturn` Bool True
    it "prints three arguments inside an AND" $
      batchAnswer bin named row "three with under and" `shouldReturn` Bool True

  -- A LET is another layout that breaks lines, and the group a connective opens
  -- flattens its line breaks: the bindings ran into the IN. Each export puts a
  -- LET in a different place; the expected answers are the fixture's own #EVAL
  -- lines under `l4 run`, for x = 7 and b true.
  describe "l4 batch keeps a LET wherever it stands" $ do
    let contexts = fixtureDir </> "batch-let-contexts.l4"
        row      = fixtureDir </> "batch-let-contexts.json"
    it "prints a LET that is an operand of an AND" $
      batchAnswer bin contexts row "let under and" `shouldReturn` Bool True
    it "prints a LET with two bindings that is an operand of an AND" $
      batchAnswer bin contexts row "let two bindings under and" `shouldReturn` Bool True
    it "prints a LET that is an arithmetic operand" $
      batchAnswer bin contexts row "let in sum" `shouldReturn` Number 15
    it "prints a LET in the OTHERWISE of a BRANCH" $
      batchAnswer bin contexts row "let in otherwise" `shouldReturn` Number 16
    it "prints a LET that is the argument of a call" $
      batchAnswer bin contexts row "let in call" `shouldReturn` Number 15
    it "prints a LET that is the condition of an IF" $
      batchAnswer bin contexts row "let in if" `shouldReturn` Number 1

  -- A chain of obligations joined by RAND or ROR is a group of operands that
  -- each break lines. Each export runs one chain against the same ten lists of
  -- events, one answer for each: TRUE when they fulfil the chain. The first
  -- list has both parties act in time; each of the others gets one party, one
  -- amount or one deadline wrong, so a re-print that changed any of them, or
  -- swapped RAND and ROR, changes an answer. The expected answers are the
  -- fixture's own #EVAL lines under `l4 run`, for lim = 10.
  describe "l4 batch keeps a chain of obligations" $ do
    let chain = fixtureDir </> "batch-obligation-chain.l4"
        row   = fixtureDir </> "batch-obligation-chain.json"
    it "keeps a RAND of two obligations" $
      batchAnswer bin chain row "both met"
        `shouldReturn` toJSON [True, False, False, False, False, False, False, False, False, False]
    it "keeps a ROR of two obligations" $
      batchAnswer bin chain row "either met"
        `shouldReturn` toJSON [True, True, True, True, True, True, False, False, False, False]
    it "keeps a RAND of three operands" $
      batchAnswer bin chain row "all three met"
        `shouldReturn` toJSON [True, False, False, False, False, False, False, False, False, False]

  -- An obligation that is nested in another's HENCE or LEST, or is the arm of a
  -- BRANCH, is not the first thing on its line, and the parser reads its parts
  -- from the column of its own PARTY. Each export runs one rule against the
  -- same ten lists of events, so a nested obligation that the re-print moved
  -- to another HENCE or LEST, or whose amount or deadline it changed, changes
  -- an answer. The expected answers are the fixture's own #EVAL lines under
  -- `l4 run`, for lim = 10 and, where a BRANCH takes its OTHERWISE, low = 2.
  describe "l4 batch keeps an obligation nested in another" $ do
    let nested = fixtureDir </> "batch-obligation-nested.l4"
        row    = fixtureDir </> "batch-obligation-nested.json"
    it "keeps an obligation in a HENCE" $
      batchAnswer bin nested row "hence met"
        `shouldReturn` toJSON [True, False, False, False, True, True, False, False, False, False]
    it "keeps an obligation in a LEST" $
      batchAnswer bin nested row "lest met"
        `shouldReturn` toJSON [True, True, True, True, True, True, True, False, False, False]
    it "keeps an obligation in a HENCE that is itself in a HENCE" $
      batchAnswer bin nested row "two deep met"
        `shouldReturn` toJSON [False, False, False, False, True, False, False, False, False, False]
    it "keeps an obligation that is the arm of a BRANCH" $
      batchAnswer bin nested row "branch met"
        `shouldReturn` toJSON [True, True, True, True, True, True, False, False, False, False]
    it "keeps the OTHERWISE of that BRANCH" $
      batchAnswer bin nested row "branch otherwise met"
        `shouldReturn` toJSON (replicate 10 True)
    it "keeps a BRANCH in the condition of an obligation in a HENCE" $
      batchAnswer bin nested row "hence with a branch met"
        `shouldReturn` toJSON [True, False, False, False, True, True, False, False, False, False]
    it "keeps the OTHERWISE of that BRANCH" $
      batchAnswer bin nested row "hence with a branch otherwise met"
        `shouldReturn` toJSON [False, False, True, False, False, False, False, False, False, False]

  -- `l4 batch` prints the checked module back and checks it again beside a
  -- generated record with a field for each input. An annotation that names an
  -- input (`%a%`) would then have two candidates and no expected type to choose
  -- between them, and `main`'s checker refuses that ("multiple definitions").
  -- `prettyLayout` writes no annotation back, so the row runs; this pins it.
  describe "l4 batch runs an export whose annotation names its input" $
    it "answers instead of refusing the printed module" $
      batchAnswer bin (fixtureDir </> "batch-nlg-input-slot.l4") (fixtureDir </> "batch-nlg-input-slot.json") "is large"
        `shouldReturn` Bool True

  -- An `@nlg` annotation is wording for the reader of a rule, not part of what
  -- the rule evaluates to. `prettyLayout` prints evaluation results, and it
  -- writes no annotation back; a printer that did would put `[a red colour]`
  -- inside `Shape OF Red [a red colour], 3`.
  describe "l4 run prints a value without its annotations" $ do
    let runOut = do
          Output code sout0 _ <- runL4 bin ["run", fixtureDir </> "annotated-values.l4"]
          code `shouldBe` ExitSuccess
          pure (filter (/= '\r') sout0)
    it "leaves an annotation off a constructor inside a value" $ do
      sout <- runOut
      sout `shouldSatisfy` ("Shape OF Red, 3" `isInfixOf`)
      sout `shouldSatisfy` ("JUST OF Green" `isInfixOf`)
      sout `shouldNotSatisfy` ("a red colour" `isInfixOf`)
      sout `shouldNotSatisfy` ("a green colour" `isInfixOf`)
    it "leaves an annotation off the party and the action of an obligation" $ do
      sout <- runOut
      sout `shouldSatisfy` ("PARTY Alice" `isInfixOf`)
      sout `shouldSatisfy` ("MUST `pay the price`" `isInfixOf`)
      sout `shouldNotSatisfy` ("the payer" `isInfixOf`)
      sout `shouldNotSatisfy` ("paying" `isInfixOf`)

  -- Regression test for smucclaw/l4-ide#906: a diamond import over the
  -- embedded-library fallback used to starve the second sibling of the shared
  -- bottom's environment. `main.l4` imports two embedded siblings
  -- (actus-daycount, actus-schedule) that both IMPORT the embedded `daydate`;
  -- `actus-schedule` uses `Days in month`, defined in `daydate`. Run under the
  -- embedded-only regime (no JL4_LIBRARY_PATH, empty XDG) so the whole closure
  -- is served by the LSP/Shake embedded fallback — exactly the path CI's
  -- JL4_LIBRARY_PATH normally hides. Before the fix `l4 check` printed
  -- "I could not find a definition for the identifier ..." errors for the
  -- starved sibling (and still exited 0, so the assertion on the text below is
  -- what fails). The same starvation stops an ordinary user file that writes
  -- `IMPORT prelude` and `IMPORT daydate` from finding `sum`; that file exits 1
  -- before the fix.
  describe "l4 embedded-library diamond imports (smucclaw/l4-ide#906)" $ do
    it "threads a transitive re-export into both diamond siblings" $ do
      Output code sout serr <- runL4EmbeddedOnly bin ["check", embeddedDiamondEntry]
      let combined = sout ++ "\n" ++ serr
      -- The starvation surfaces as an out-of-scope error on daydate's exports.
      when ("could not find a definition" `isInfixOf` combined) $
        expectationFailure $
          "Diamond sibling was starved of the embedded `daydate` environment:\n"
          ++ "--- stdout ---\n" ++ sout
          ++ "\n--- stderr ---\n" ++ serr
      case code of
        ExitSuccess -> pure ()
        ExitFailure n -> expectationFailure $
          "Expected the embedded-fallback diamond to check clean, but l4 exited "
          ++ show n ++ "\n--- stdout ---\n" ++ sout
          ++ "\n--- stderr ---\n" ++ serr

  -- Regression tests for specs/as-built/import-resolution.md (Option B′ ordering +
  -- Option E shadow warning). All run in the dev regime: JL4_LIBRARY_PATH
  -- unset, XDG_DATA_HOME pointed at a fabricated store. The incident being
  -- guarded against (§3.1 there): a machine-global XDG symlink silently
  -- shadowing the stdlib the binary was built with.
  describe "l4 library resolution shadow (B′)" $ do
    let mkXdgStore name libFileName mkLib = do
          tmp <- getTemporaryDirectory
          let xdgHome = tmp </> name
              store = xdgHome </> "jl4" </> "libraries"
          removePathForcibly xdgHome
          createDirectoryIfMissing True store
          _ <- mkLib (store </> libFileName)
          pure xdgHome
        poison = "this is not L4 at all ("

    it "embedded stdlib outranks a poisoned machine-global XDG copy" $ do
      xdgHome <- mkXdgStore "l4-shadow-xdg-poison" "prelude.l4" \p -> writeFile p poison
      Output code sout serr <- runL4WithXdgHome xdgHome bin ["check", shadowEmbeddedEntry]
      case code of
        ExitSuccess -> pure ()
        ExitFailure n -> expectationFailure $
          "Expected the embedded prelude to outrank the poisoned XDG copy, but l4 exited "
          ++ show n ++ "\n--- stdout ---\n" ++ sout
          ++ "\n--- stderr ---\n" ++ serr
      -- Option E: two differing copies were visible; the warning names them
      -- and the chosen one, at a priority the CLI actually prints. The two rows
      -- are asserted whole, with their markers: that the words "embedded
      -- stdlib" and "XDG data dir" appear somewhere in the output proves
      -- nothing, because the unresolved-import error and the parse error in
      -- the poisoned file name them too. On plain main, which has no warning,
      -- the poisoned file is reported as a parse error and the check still
      -- exits 0.
      serr `shouldSatisfy` ("Multiple differing copies of module `prelude`" `isInfixOf`)
      serr `shouldSatisfy` ("[chosen]   embedded stdlib" `isInfixOf`)
      serr `shouldSatisfy` ("[shadowed] XDG data dir" `isInfixOf`)

    -- The example below makes a symbolic link, and is marked pending where the
    -- account may not make one (Windows without the symlink privilege). This
    -- pins that path: a link made in a folder the account may not write to is
    -- reported, not thrown.
    it "reports a link it may not create, instead of throwing" $ do
      tmp <- getTemporaryDirectory
      let locked = tmp </> "l4-shadow-locked"
          target = tmp </> "l4-shadow-locked-target.l4"
          open' = setOwnerWritable True (setOwnerSearchable True (setOwnerReadable True emptyPermissions))
      removePathForcibly locked
      createDirectoryIfMissing True locked
      writeFile target poison
      setPermissions locked emptyPermissions
      r <- tryLink target (locked </> "prelude.l4") `finally` setPermissions locked open'
      case r of
        Left why -> why `shouldSatisfy` ("cannot create a symbolic link" `isInfixOf`)
        Right () -> pendingWith "this account can make a link in a read-only folder (root, or a platform that ignores the mode)"

    it "dereferences symlinks when naming the shadowed copy" $ do
      tmp <- getTemporaryDirectory
      let target = tmp </> "l4-shadow-poison-target.l4"
      writeFile target poison
      realTarget <- canonicalizePath target
      xdgHome <- mkXdgStore "l4-shadow-xdg-symlink" "prelude.l4" \p -> linkOrPending target p
      Output code _sout serr <- runL4WithXdgHome xdgHome bin ["check", shadowEmbeddedEntry]
      code `shouldBe` ExitSuccess
      -- The warning must print the symlink's real target, so a reader can see
      -- WHICH checkout/file a machine-global entry actually points at.
      serr `shouldSatisfy` (realTarget `isInfixOf`)

    it "a project-local prelude override still outranks the embedded stdlib" $ do
      xdgHome <- mkXdgStore "l4-shadow-xdg-empty" "unused.txt" \_ -> pure ()
      Output code sout serr <- runL4WithXdgHome xdgHome bin ["check", shadowSiblingEntry]
      -- main.l4 uses `shadow marker`, defined only in the fixture's local
      -- prelude.l4 — this checks clean iff the project-scoped copy won.
      case code of
        ExitSuccess -> pure ()
        ExitFailure n -> expectationFailure $
          "Expected the project-local prelude override to win, but l4 exited "
          ++ show n ++ "\n--- stdout ---\n" ++ sout
          ++ "\n--- stderr ---\n" ++ serr

    it "identical copies do not warn (content gate, non-embedded module)" $ do
      -- `shadow-extra` is NOT an embedded module; it exists beside the
      -- importing file AND in the XDG store, byte-identical. Two sources, one
      -- content: the Option E warning must stay silent.
      localCopy <- readFile (fixtureDir </> "library-shadow" </> "xdg-extra" </> "shadow-extra.l4")
      xdgHome <- mkXdgStore "l4-shadow-xdg-identical" "shadow-extra.l4" \p -> writeFile p localCopy
      Output code _sout serr <- runL4WithXdgHome xdgHome bin ["check", shadowExtraEntry]
      code `shouldBe` ExitSuccess
      serr `shouldSatisfy` (not . ("Multiple differing copies" `isInfixOf`))

    it "differing copies of the same non-embedded module do warn" $ do
      xdgHome <- mkXdgStore "l4-shadow-xdg-differing" "shadow-extra.l4" \p ->
        writeFile p "`something else entirely` MEANS TRUE\n"
      Output code _sout serr <- runL4WithXdgHome xdgHome bin ["check", shadowExtraEntry]
      -- The project-scoped copy wins either way; the differing ambient copy
      -- must be called out.
      code `shouldBe` ExitSuccess
      serr `shouldSatisfy` ("Multiple differing copies of module `shadow-extra`" `isInfixOf`)

  -- Precedence has to survive HOW THE ENTRY FILE IS SPELLED, and it has to
  -- reach embedded importers, not just the top-level module. Neither property
  -- was covered: every fixture path above carries a directory component, so
  -- @rootDirectory@ was never "."; and no fixture put a project copy of a module
  -- that an EMBEDDED library imports. Both gaps hid live precedence inversions
  -- on unstable. Plain main shows only the second: the bare-entry cases pass
  -- there too, and the embedded-importer cases are what fail.
  describe "l4 library resolution: entry-path spelling and embedded importers" $ do
    -- `l4 check main.l4`, run from inside the project — the ordinary way a user
    -- invokes the CLI, and the one that makes the resolver's root directory ".".
    let checkFrom dir = do
          absDir <- makeAbsolute dir
          runL4EmbeddedOnlyIn (Just absDir) bin ["check", "main.l4"]

    it "a project-local prelude override wins when the entry file is named bare" $ do
      -- Byte-for-byte the sibling-wins fixture the test above already uses, run
      -- as `l4 check main.l4` instead of `l4 check <dir>/main.l4`. The verdict
      -- must not depend on the spelling: main.l4 uses `shadow marker`, which
      -- only the fixture's own prelude.l4 defines.
      --
      -- Plain main passes this too. It is here because the change makes the
      -- embedded stdlib a candidate URI of its own (`jl4-embedded:`), and a
      -- version of the idea that registered it at a file-shaped key made the
      -- embedded prelude beat the project's when the root directory was ".",
      -- so this exited 1 with "I could not find a definition for the identifier
      -- `shadow marker`".
      Output code sout serr <- checkFrom shadowSiblingDir
      case code of
        ExitSuccess -> pure ()
        ExitFailure n -> expectationFailure $
          "Expected the project-local prelude override to win for a bare entry\
          \ path too, but l4 exited " ++ show n
          ++ "\n--- stdout ---\n" ++ sout
          ++ "\n--- stderr ---\n" ++ serr

    it "the embedded stdlib still wins with a bare entry path when nothing shadows it" $ do
      -- The other direction, so the fix above cannot be "never consult the
      -- embedded stdlib": embedded-wins/main.l4 has no project-local prelude, so
      -- the embedded copy must serve it.
      Output code sout serr <- checkFrom shadowEmbeddedDir
      case code of
        ExitSuccess -> pure ()
        ExitFailure n -> expectationFailure $
          "Expected the embedded prelude to serve a bare entry path, but l4 exited "
          ++ show n ++ "\n--- stdout ---\n" ++ sout
          ++ "\n--- stderr ---\n" ++ serr

    -- The names, not just the import. embedded-wins/main.l4 above only writes
    -- the `IMPORT`, so it cannot tell a prelude that is in scope from one that
    -- is not. With the entry file named bare and nothing on disk to find, plain
    -- main binds none of the prelude's names: `cd project && l4 run total.l4`
    -- answers "I could not find a definition for the identifier `sum`" and
    -- exits 1, while `l4 run project/total.l4` works.
    it "a bare entry path still brings the stdlib's names into scope" $ do
      tmp <- getTemporaryDirectory
      let work = tmp </> "l4-bare-entry-stdlib-names"
      removePathForcibly work
      createDirectoryIfMissing True work
      writeFile (work </> "total.l4") (unlines ["IMPORT prelude", "", "#EVAL sum (LIST 1, 2, 3)"])
      Output code sout serr <- runL4EmbeddedOnlyIn (Just work) bin ["run", "total.l4"]
      removePathForcibly work
      let combined = sout ++ "\n" ++ serr
      when ("could not find a definition" `isInfixOf` combined) $
        expectationFailure ("`sum` was not in scope after IMPORT prelude:\n" ++ combined)
      code `shouldBe` ExitSuccess

    -- One module name, one source, including for importers that are themselves
    -- embedded libraries. embedded-importer/daydate.l4 is a deliberately
    -- narrower override of a module the embedded `actus-schedule` imports and
    -- uses; binding `actus-schedule` to it must surface an arity error against
    -- `actus-schedule` itself. Before the change this checked clean: `main` saw
    -- the project `daydate` while `actus-schedule` quietly kept the embedded one.
    --
    -- An error inside an imported module fails the check, as one in the entry
    -- file does, so the exit code is asserted too. The text is the evidence of
    -- WHICH module it is: the arity error names `actus-schedule`, and the shadow
    -- warning names the chosen project copy.
    --
    -- The positive control is the `embedded-diamond` test above: the same
    -- embedded closure with no project override checks clean.
    let expectEmbeddedImporterSeesOverride label run =
          it label $ do
            Output code _sout serr <- run
            code `shouldBe` ExitFailure 1
            -- The diagnostic must land on the EMBEDDED importer, which is the
            -- whole point: that is the module that changed source.
            serr `shouldSatisfy` ("actus-schedule" `isInfixOf`)
            -- ...and the shadow warning must be telling the truth when it says
            -- the chosen copy is used wherever the module is imported.
            serr `shouldSatisfy` ("Multiple differing copies of module `daydate`" `isInfixOf`)
            serr `shouldSatisfy` ("[chosen]   project root" `isInfixOf`)

    expectEmbeddedImporterSeesOverride
      "an embedded library sees the project-local override too"
      (runL4EmbeddedOnly bin ["check", shadowImporterEntry])

    expectEmbeddedImporterSeesOverride
      "...and also when the entry file is named bare"
      (checkFrom shadowImporterDir)

    -- With the entry file named bare, the project root and the importing
    -- file's directory are the same directory, so the root tier and the
    -- importer-relative tier probe ONE file. The warning listed it twice, once
    -- as [chosen] and once as [shadowed], which reads as a copy shadowing itself.
    it "the shadow warning lists a copy once when two tiers name the same file" $ do
      Output code sout serr <- checkFrom shadowSiblingDir
      case code of
        ExitSuccess -> pure ()
        ExitFailure n -> expectationFailure $
          "Expected the project-local prelude override to win, but l4 exited "
          ++ show n ++ "\n--- stdout ---\n" ++ sout ++ "\n--- stderr ---\n" ++ serr
      serr `shouldSatisfy` ("Multiple differing copies of module `prelude`" `isInfixOf`)
      -- Two copies are visible, the project's prelude.l4 and the embedded
      -- stdlib: two rows, the first chosen and the second shadowed.
      let rows = [ l | l <- lines serr, "  [chosen]" `isPrefixOf` l || "  [shadowed]" `isPrefixOf` l ]
      map (takeWhile (/= ']')) rows `shouldBe` ["  [chosen", "  [shadowed"]
      length (filter ("prelude.l4" `isInfixOf`) rows) `shouldBe` 1

    -- Two rules resolve every IMPORT: the one that builds the import graph
    -- (GetImportEdges) and the one that collects typecheck dependencies
    -- (GetImports). Each used to log "Module not found" at Warning, so one
    -- mistake printed two warnings, and both landed in `--json` diagnostics.
    it "warns once about an unresolved import, not once per rule that resolves it" $ do
      tmp <- getTemporaryDirectory
      let work    = tmp </> "l4-import-missing-warns-once"
          warning = "Module not found: zz no such module"
          occurrences needle hay = length (filter (needle `isPrefixOf`) (tails hay))
      removePathForcibly work
      createDirectoryIfMissing True work
      writeFile (work </> "importer.l4") "IMPORT `zz no such module`\n"
      let runIn args = runL4EmbeddedOnlyIn (Just work) bin args
      Output _ _ serr <- runIn ["check", "importer.l4"]
      occurrences warning serr `shouldBe` 1
      -- `l4 check --json` and `l4 run --json` carry the Warning lines in
      -- `diagnostics`; each must carry this one once.
      Output _ checkJson _ <- runIn ["check", "--json", "importer.l4"]
      occurrences warning checkJson `shouldBe` 1
      Output _ runJson _ <- runIn ["run", "--json", "importer.l4"]
      occurrences warning runJson `shouldBe` 1
      -- `l4 ast` only parses, and a parse reads no import, so it says
      -- nothing about one.
      Output _ _ astErr <- runIn ["ast", "importer.l4"]
      occurrences warning astErr `shouldBe` 0
      removePathForcibly work

  Prove.spec bin
  Verify.spec bin
  Coverage.spec bin
  Lts.spec bin
  buildVersionSpec bin
  buildIdentitySpec

-- | Run one row through @l4 batch@ and return its result, failing the test
-- unless the row's status is @success@.
batchAnswer :: FilePath -> FilePath -> FilePath -> String -> IO Value
batchAnswer bin file inputs entry = do
  row <- batchRow bin file inputs entry
  case objField row "output" of
    Just (Array outs) | (o : _) <- foldr (:) [] outs, Just r <- objField o "result" -> pure r
    other -> expectationFailure ("no result in batch output: " ++ show other) >> error "unreachable"

-- | Like 'batchAnswer', but every result of the row, in the order of the
-- output, so that a test can see there is no result besides the entry's.
batchResults :: FilePath -> FilePath -> FilePath -> String -> IO [Value]
batchResults bin file inputs entry = do
  row <- batchRow bin file inputs entry
  case objField row "output" of
    Just (Array outs) -> pure [ r | o <- foldr (:) [] outs, Just r <- [objField o "result"] ]
    other -> expectationFailure ("no output in batch row: " ++ show other) >> error "unreachable"

-- | The first row of @l4 batch@ with one entry, once the run exited with
-- success and the row's status is @success@.
batchRow :: FilePath -> FilePath -> FilePath -> String -> IO Value
batchRow bin file inputs entry = do
  Output code sout serr <- runL4 bin ["batch", file, "-i", inputs, "-e", entry]
  unless (code == ExitSuccess) $
    expectationFailure ("l4 batch exited " ++ show code ++ "\nstdout:\n" ++ sout ++ "\nstderr:\n" ++ serr)
  row <- case lines sout of
    (l : _) -> either (\err -> expectationFailure ("NDJSON parse failed: " ++ err ++ "\n" ++ l) >> error "unreachable")
                      pure (eitherDecode (BSL8.pack l))
    []      -> expectationFailure "l4 batch printed no rows" >> error "unreachable"
  objField row "status" `shouldBe` Just (String "success")
  pure row

----------------------------------------------------------------------------
-- The line that names a build
----------------------------------------------------------------------------

-- | Files the build-identity tests need, relative to @jl4/@.
buildIdentityScript, buildIdentityPackageJson :: FilePath
buildIdentityScript      = "../etc/build-identity.sh"
buildIdentityPackageJson = "../ts-apps/vscode/package.json"

-- | doc/test-docs.sh's check of what @l4 run@ printed, relative to @jl4/@.
checkRunOutputScript :: FilePath
checkRunOutputScript = "../doc/check-l4-run-output.sh"

-- | No white space at either end, and any run of it inside a single space: how
-- the renderer treats each part, so a value with a line break in it still gives
-- one line.
buildOneLine :: String -> String
buildOneLine = unwords . words

-- | The line this build should print, when the variables it was built with are
-- in the environment of the test run: the release, then the branch (@unknown@
-- if none), the first seven characters of the commit and the date in brackets,
-- with the commit and the date left out when empty. 'Nothing' when there is no
-- release, and the build is a @dev@ build.
--
-- This restates the format of @LSP.L4.BuildInfo.renderBuildInfo@ on purpose, so
-- that the test does not use the code it checks.
buildExpectedFromEnvironment :: IO (Maybe String)
buildExpectedFromEnvironment = do
  release <- buildOneLine . fromMaybe "" <$> lookupEnv "L4_BUILD_RELEASE"
  branch <- buildOneLine . fromMaybe "" <$> lookupEnv "L4_BUILD_BRANCH"
  commit <- buildOneLine . fromMaybe "" <$> lookupEnv "L4_BUILD_COMMIT"
  date <- buildOneLine . fromMaybe "" <$> lookupEnv "L4_BUILD_DATE"
  let details = (if null branch then "unknown" else branch) : filter (not . null) [take 7 commit, date]
  pure $
    if null release
      then Nothing
      else Just (release ++ " (" ++ intercalate ", " details ++ ")")

-- | Find the @jl4-repl@ binary: @L4_REPL_BIN@, else the one Cabal built for
-- this test suite.
locateReplBinary :: IO (Maybe FilePath)
locateReplBinary = do
  fromEnv <- lookupEnv "L4_REPL_BIN"
  case fromEnv of
    Just p -> do
      ok <- doesFileExist p
      pure (if ok then Just p else Nothing)
    Nothing -> do
      (code, out, _) <- readCreateProcessWithExitCode (proc "cabal" ["list-bin", "exe:jl4-repl"]) ""
      let path = takeWhile (`notElem` ("\r\n" :: String)) out
      ok <- doesFileExist path
      pure (if code == ExitSuccess && ok then Just path else Nothing)

-- | The REPL's reply to each query, with the file loaded, run in @work@
-- because the REPL keeps a history file in the directory it is in.
replRepliesFor :: FilePath -> FilePath -> FilePath -> [String] -> IO [T.Text]
replRepliesFor work repl file queries = snd <$> replSessionFor work repl file queries

-- | The same, with what the REPL printed before its first prompt: its banner,
-- and what it said on loading the file.
replSessionFor :: FilePath -> FilePath -> FilePath -> [String] -> IO (T.Text, [T.Text])
replSessionFor work repl file queries = do
  absFile <- makeAbsolute file
  (Just hin, Just hout, Just herr, ph) <- createProcess (proc repl [absFile])
    { std_in = CreatePipe, std_out = CreatePipe, std_err = CreatePipe, cwd = Just work }
  hPutStr hin (unlines (queries <> [":quit"]))
  hClose hin
  hSetBinaryMode hout True
  hSetBinaryMode herr True
  soutBytes <- BS.hGetContents hout
  _ <- BS.hGetContents herr
  _ <- waitForProcess ph
  let out = T.pack (filter (/= '\r') (T.unpack (TE.decodeUtf8Lenient soutBytes)))
      (loaded, prompts) = T.breakOn "jl4> " out
  pure (T.strip loaded, map T.strip (take (length queries) (drop 1 (T.splitOn "jl4> " prompts))))

-- | Start @l4 lsp@, initialize it and open the file in it, then hand the
-- action the file's URI, a way to send a notification, and a way to send a
-- request and wait for its answer, which is 'Nothing' if none came within two
-- minutes. A request from the server in the meantime is answered with @null@.
withOpenDocument :: FilePath -> FilePath -> (T.Text -> (T.Text -> Value -> IO ()) -> (T.Text -> Value -> IO (Maybe Value)) -> IO a) -> IO a
withOpenDocument l4 file act = do
  absFile <- makeAbsolute file
  source <- TE.decodeUtf8 <$> BS.readFile absFile
  let uri = LSP.getUri (LSP.filePathToUri absFile)
  (Just hin, Just hout, Just herr, ph) <-
    createProcess (proc l4 ["lsp"]) {std_in = CreatePipe, std_out = CreatePipe, std_err = CreatePipe}
  mapM_ (`hSetBinaryMode` True) [hin, hout, herr]
  _ <- forkIO (void (BS.hGetContents herr))
  nextId <- newIORef (1 :: Int)
  let send v = do
        let body = BSL8.toStrict (Aeson.encode v)
        BS.hPut hin (BS8.pack ("Content-Length: " ++ show (BS.length body) ++ "\r\n\r\n") <> body)
        hFlush hin
      notify :: T.Text -> Value -> IO ()
      notify method params =
        send (Aeson.object ["jsonrpc" Aeson..= ("2.0" :: T.Text), "method" Aeson..= method, "params" Aeson..= params])
      request :: T.Text -> Value -> IO (Maybe Value)
      request method params = do
        n <- atomicModifyIORef' nextId (\k -> (k + 1, k))
        send (Aeson.object ["jsonrpc" Aeson..= ("2.0" :: T.Text), "id" Aeson..= n, "method" Aeson..= method, "params" Aeson..= params])
        let await = readLspMessage hout >>= \case
              Nothing -> pure Nothing
              Just msg -> case Aeson.decodeStrict msg of
                Just v
                  | Just _ <- v `objField` "method", Just rid <- v `objField` "id" -> do
                      send (Aeson.object ["jsonrpc" Aeson..= ("2.0" :: T.Text), "id" Aeson..= rid, "result" Aeson..= Null])
                      await
                  | Just rid <- v `objField` "id", rid == toJSON n -> pure (Just v)
                _ -> await
        fromMaybe Nothing <$> timeout 120000000 await
      stop = do
        terminateProcess ph
        void (waitForProcess ph)
        void (try (hClose hin) :: IO (Either IOException ()))
  flip finally stop $ do
    _ <- request "initialize" (Aeson.object ["processId" Aeson..= Null, "rootUri" Aeson..= Null, "capabilities" Aeson..= Aeson.object []])
    notify "initialized" (Aeson.object [])
    notify "textDocument/didOpen" (Aeson.object
      [ "textDocument" Aeson..= Aeson.object
          [ "uri" Aeson..= uri, "languageId" Aeson..= ("l4" :: T.Text), "version" Aeson..= (1 :: Int), "text" Aeson..= source ]
      ])
    act uri notify request

-- | One @Content-Length@-framed LSP message from a handle, or 'Nothing' at end
-- of input.
readLspMessage :: Handle -> IO (Maybe BS.ByteString)
readLspMessage h = go BS.empty
  where
    go acc
      | "\r\n\r\n" `BS.isSuffixOf` acc = body acc
      | otherwise = do
          c <- BS.hGet h 1
          if BS.null c then pure Nothing else go (acc <> c)
    body header =
      case [ BS8.readInt (BS8.dropWhile Char.isSpace (BS.drop 1 (BS8.dropWhile (/= ':') l)))
           | l <- BS8.lines header, "content-length" `BS.isPrefixOf` BS8.map toLowerAscii l ] of
        Just (n, _) : _ -> Just <$> BS.hGet h n
        _ -> pure Nothing
    toLowerAscii c = if c >= 'A' && c <= 'Z' then toEnum (fromEnum c + 32) else c

-- | Start a language server, send it @initialize@, and give back its answer and
-- everything it wrote to stderr up to being stopped. 'Nothing' for the answer if
-- none came within a minute.
initializeLspServer :: FilePath -> [String] -> IO (Maybe Value, String)
initializeLspServer program args = do
  (Just hin, Just hout, Just herr, ph) <-
    createProcess (proc program args) {std_in = CreatePipe, std_out = CreatePipe, std_err = CreatePipe}
  mapM_ (`hSetBinaryMode` True) [hin, hout, herr]
  errVar <- newEmptyMVar
  _ <- forkIO (BS.hGetContents herr >>= putMVar errVar)
  let request = BS8.pack "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"processId\":null,\"rootUri\":null,\"capabilities\":{}}}"
  BS.hPut hin (BS8.pack ("Content-Length: " ++ show (BS.length request) ++ "\r\n\r\n") <> request)
  hFlush hin
  answered <- timeout 60000000 (readLspMessage hout)
  terminateProcess ph
  void (waitForProcess ph)
  _ <- try (hClose hin) :: IO (Either IOException ())
  errBytes <- takeMVar errVar
  pure
    ( case answered of
        Just (Just msg) -> Aeson.decode (BSL8.fromStrict msg)
        _ -> Nothing
    , T.unpack (TE.decodeUtf8Lenient errBytes)
    )

-- | The line a binary must print for @--version@: exactly what
-- 'buildExpectedFromEnvironment' says, or @dev@ when the environment names no
-- release. Windows ends a line with carriage return and line feed, so the
-- carriage returns are dropped first.
checkVersionLine :: Maybe String -> String -> Expectation
checkVersionLine expected sout =
  filter (/= '\r') sout `shouldBe` fromMaybe "dev" expected ++ "\n"

-- | Black-box tests for the line that names a build (@LSP.L4.BuildInfo@):
-- @l4 --version@, the language server's @serverInfo@ and its start-up log line.
--
-- What a binary prints is fixed when it is compiled, so these tests cannot set
-- it. They compare it with the variables that are in the environment of the
-- test run. The release workflow (@main-tag.yml@) writes the variables for the
-- build step and the test step alike, so there the test fails if the bake did
-- not take: a release binary that says @dev@, or says the wrong release. Without
-- the variables the binary must say @dev@.
buildVersionSpec :: FilePath -> Spec
buildVersionSpec bin = describe "the line that names a build" $ do

  describe "l4 --version" $ do
    it "prints one line naming the build, and nothing else, and succeeds" $ do
      expected <- buildExpectedFromEnvironment
      Output code sout serr <- runL4 bin ["--version"]
      code `shouldBe` ExitSuccess
      filter (/= '\r') serr `shouldBe` ""
      checkVersionLine expected sout

    it "is listed in l4 --help" $ do
      Output _ sout _ <- runL4 bin ["--help"]
      sout `shouldSatisfy` ("--version" `isInfixOf`)

  describe "the language server" $ do
    it "reports the line as serverInfo, and logs it when it starts" $
      startsAsServer bin ["lsp"]

    it "is what l4 runs when it is started as jl4-lsp, whose options it then takes" $
      -- The second is the name of a release's file for one platform.
      forM_ ["jl4-lsp", "jl4-lsp-linux-arm64"] \name ->
        withSystemTempDirectory "l4-as-jl4-lsp" \dir -> do
          let named = dir </> (if Info.os == "mingw32" then name <.> "exe" else name)
          program <- makeAbsolute bin
          if Info.os == "mingw32" then copyFile program named else createFileLink program named
          startsAsServer named []
          startsAsServer named ["--cwd", dir]
          Output code sout _ <- runL4 named ["--version"]
          code `shouldBe` ExitSuccess
          expected <- buildExpectedFromEnvironment
          checkVersionLine expected sout
 where
    startsAsServer program args = do
      expected <- buildExpectedFromEnvironment
      (answer, stderrText) <- initializeLspServer program args
      let line = fromMaybe "dev" expected
          serverInfo = answer >>= (`objField` "result") >>= (`objField` "serverInfo")
      fmap (`objField` "name") serverInfo `shouldBe` Just (Just (String "jl4-lsp"))
      fmap (`objField` "version") serverInfo `shouldBe` Just (Just (String (T.pack line)))
      stderrText `shouldSatisfy` (("| Info | jl4-lsp " ++ line) `isInfixOf`)

-- | Tests for @etc/build-identity.sh@, which the release workflow
-- (@main-tag.yml@) runs to write the variables that @LSP.L4.BuildInfo@ bakes
-- into @l4@. What the binary prints is tested in
-- 'buildVersionSpec'.
buildIdentitySpec :: Spec
buildIdentitySpec = describe "etc/build-identity.sh" $ do
  let posixOnly act
        | Info.os == "mingw32" = pendingWith "needs a POSIX shell; the release workflow runs it on Windows under Git Bash"
        | otherwise = act
      -- The parent's environment, less the three variables a workflow run sets
      -- (CI has them), plus the ones the case gives.
      runScript set = do
        parent <- getEnvironment
        let inherited = [kv | kv@(k, _) <- parent, k `notElem` ["GITHUB_RUN_NUMBER", "GITHUB_SHA", "GITHUB_REF_NAME"]]
        readCreateProcessWithExitCode (proc "bash" [buildIdentityScript]) {env = Just (inherited ++ set)} ""
      sha = "0123456789abcdef0123456789abcdef01234567"
      datePrefix = "L4_BUILD_DATE=" :: String
      isDate d = length d == 10 && all isDigit (take 4 d) && d !! 4 == '-' && all isDigit (take 2 (drop 5 d))
                   && d !! 7 == '-' && all isDigit (drop 8 d)

  it "prints the release, the first seven characters of the commit, and today, one VAR=value per line" $ posixOnly $ do
    (code, out, _) <- runScript [("GITHUB_RUN_NUMBER", "91"), ("GITHUB_SHA", sha), ("GITHUB_REF_NAME", "main")]
    code `shouldBe` ExitSuccess
    package <- BS.readFile buildIdentityPackageJson
    let version = case Aeson.decodeStrict package >>= (`objField` "version") of
          Just (String v) -> T.unpack v
          _ -> ""
        majorMinor = reverse (drop 1 (dropWhile (/= '.') (reverse version)))
    version `shouldSatisfy` (not . null)
    case lines out of
      [r, b, c, d] -> do
        r `shouldBe` "L4_BUILD_RELEASE=" ++ majorMinor ++ ".91"
        b `shouldBe` "L4_BUILD_BRANCH=main"
        c `shouldBe` "L4_BUILD_COMMIT=0123456"
        d `shouldSatisfy` isPrefixOf datePrefix
        drop (length datePrefix) d `shouldSatisfy` isDate
      other -> expectationFailure ("expected four lines, got " ++ show other)

  it "names the branch the workflow ran on, whatever it is called" $ posixOnly $ do
    (code, out, _) <- runScript [("GITHUB_RUN_NUMBER", "91"), ("GITHUB_SHA", sha), ("GITHUB_REF_NAME", "feature/x")]
    code `shouldBe` ExitSuccess
    lines out `shouldSatisfy` ("L4_BUILD_BRANCH=feature/x" `elem`)

  it "says unknown when the workflow gave no branch, and does not ask Git" $ posixOnly $ do
    (code, out, _) <- runScript [("GITHUB_RUN_NUMBER", "91"), ("GITHUB_SHA", sha)]
    code `shouldBe` ExitSuccess
    lines out `shouldSatisfy` ("L4_BUILD_BRANCH=unknown" `elem`)

  it "refuses to print anything without a run number, so a local run cannot pass for a release" $ posixOnly $ do
    (code, out, err) <- runScript [("GITHUB_SHA", sha)]
    code `shouldSatisfy` (/= ExitSuccess)
    out `shouldBe` ""
    err `shouldSatisfy` ("GITHUB_RUN_NUMBER" `isInfixOf`)

  it "refuses to print anything without a commit" $ posixOnly $ do
    (code, out, err) <- runScript [("GITHUB_RUN_NUMBER", "91")]
    code `shouldSatisfy` (/= ExitSuccess)
    out `shouldBe` ""
    err `shouldSatisfy` ("GITHUB_SHA" `isInfixOf`)

-- | A stand-in for jl4-service, for `l4 deploy`: a new deployment's lookup is
-- a 404, an upload is accepted as a job that is applied at once, and the
-- deployment is then ready. With @reportsRefused@ it names `apply twice` as
-- refused, as jl4-service does; without, it names nothing, as a service built
-- before it left such an export out does. With @nameServed@, the refused
-- entry says its name is still served by an @export whose name matches it.
-- The action gets the port and the number of uploads so far.
withFakeService :: Bool -> Bool -> (Int -> IORef Int -> IO a) -> IO a
withFakeService reportsRefused nameServed act = do
  uploads <- newIORef (0 :: Int)
  let reply code v = Wai.responseLBS code [(HTTP.hContentType, "application/json")] (Aeson.encode v)
      refused =
        [ Aeson.object $
            [ "name" Aeson..= ("apply twice" :: T.Text)
            , "file" Aeson..= ("deploy-export-refused.l4" :: T.Text)
            , "reasons" Aeson..= ["`apply twice` cannot be deployed, because its input `f` is a function." :: T.Text]
            ]
            <> [ "nameServed" Aeson..= True | nameServed ]
        | reportsRefused ]
      ready name = Aeson.object
        [ "id" Aeson..= name
        , "status" Aeson..= ("ready" :: T.Text)
        , "metadata" Aeson..= Aeson.object
            ( [ "functions" Aeson..= [Aeson.object ["name" Aeson..= ("double" :: T.Text)]]
              , "version" Aeson..= ("v" :: T.Text)
              , "createdAt" Aeson..= ("2026-11-24T00:00:00Z" :: T.Text)
              ]
              <> [ "refusedExports" Aeson..= refused | reportsRefused ] )
        ]
      app req respond = case (Wai.requestMethod req, Wai.pathInfo req) of
        ("POST", ["deployments"]) -> do
          _ <- Wai.strictRequestBody req
          atomicModifyIORef' uploads (\n -> (n + 1, ()))
          respond (reply HTTP.status202 (Aeson.object ["status" Aeson..= ("compiling" :: T.Text), "updateId" Aeson..= ("job1" :: T.Text)]))
        ("GET", ["deployments", _, "updates", job]) ->
          respond (reply HTTP.status200 (Aeson.object ["updateId" Aeson..= job, "status" Aeson..= ("applied" :: T.Text)]))
        ("GET", ["deployments", name]) -> do
          n <- readIORef uploads
          if n == 0
            then respond (Wai.responseLBS HTTP.status404 [] "")
            else respond (reply HTTP.status200 (ready name))
        _ -> respond (Wai.responseLBS HTTP.status404 [] "")
  testWithApplication (pure app) \port -> act port uploads
