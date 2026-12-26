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
module Main where

import Control.Applicative ((<|>))
import Control.Concurrent (forkIO, threadDelay)
import Control.Exception (IOException, finally, try)
import Control.Monad (forM, forM_, unless, void, when)
import qualified Data.Char as Char
import Data.Char (isAlpha, isDigit, isSpace, toLower)
import Data.List (dropWhileEnd, isInfixOf, isPrefixOf, isSuffixOf, nub, sort, stripPrefix, tails)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as BS8
import qualified Data.ByteString.Lazy.Char8 as BSL8
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import qualified Data.Aeson as Aeson
import Data.Aeson (Value(..), eitherDecode, toJSON)
import Data.Foldable (toList, traverse_)
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef)
import Data.Maybe (fromMaybe, isJust)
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
  , removePathForcibly
  , setOwnerReadable
  , setOwnerSearchable
  , setOwnerWritable
  , setPermissions
  )
import System.Environment (getEnvironment, lookupEnv)
import System.Exit (ExitCode(..), exitFailure)
import System.FilePath ((</>), isAbsolute, normalise, takeDirectory, takeFileName)
import qualified System.Info as Info
import System.IO (Handle, hClose, hFlush, hPutStr, hSetBinaryMode)
import System.IO.Temp (withSystemTempDirectory)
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
import qualified Network.HTTP.Types as HTTP
import qualified Network.Wai as Wai
import Network.Wai.Handler.Warp (testWithApplication)
import qualified Language.LSP.Protocol.Types as LSP
-- for 'replSession' and the tests of the REPL after a file changes on disk
import System.Directory (removeFile, renameFile)
import System.IO (IOMode (..), withFile)
import System.Process (withCreateProcess)

import CliTest.Common
import qualified CliTest.AllocationBudget as AllocationBudget
import qualified CliTest.Blawx as Blawx
import qualified CliTest.BuildIdentity as BuildIdentity
import qualified CliTest.BuildVersion as BuildVersion
import qualified CliTest.Catala as Catala
import qualified CliTest.RecordUpdate as RecordUpdate
import qualified CliTest.UnknownNames as UnknownNames
import qualified CliTest.Coverage as Coverage
import qualified CliTest.CoverageDates as CoverageDates
import qualified CliTest.CoverageDayNumbers as CoverageDayNumbers
import qualified CliTest.BreachText as BreachText
import qualified CliTest.DatedTrace as DatedTrace
import qualified CliTest.NumberTraceClock as NumberTraceClock
import qualified CliTest.StampOrder as StampOrder
import qualified CliTest.TraceOrder as TraceOrder
import qualified CliTest.DmnBpmn as DmnBpmn
import qualified CliTest.Ledger as Ledger
import qualified CliTest.Lint as Lint
import qualified CliTest.Explore as Explore
import qualified CliTest.ListExports as ListExports
import qualified CliTest.ManyFiles as ManyFiles
import qualified CliTest.OutputBytes as OutputBytes
import qualified CliTest.RunImported as RunImported
import qualified CliTest.Budgets as Budgets
import qualified CliTest.Deploy as Deploy
import qualified CliTest.JsonDecode as JsonDecode
import qualified CliTest.ArithLayout as ArithLayout
import qualified CliTest.HistoryNote as HistoryNote
import qualified CliTest.SiblingReads as SiblingReads
import qualified CliTest.WithOverride as WithOverride
import qualified CliTest.DeprecatedTypically as DeprecatedTypically
import qualified CliTest.Extensions as Extensions
import qualified CliTest.Docassemble as Docassemble
import qualified CliTest.OpenFisca as OpenFisca
import qualified CliTest.Prove as Prove
import qualified CliTest.Yscript as Yscript

----------------------------------------------------------------------------
-- Helpers carried from main (sync of 2026-11-22)
----------------------------------------------------------------------------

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

-- | The text of the @Evaluation[n]@ block in the output of @l4 run@: from its
-- header up to the next block's header, or to the end. Empty when there is no
-- such block. Written against text whose carriage returns are already gone.
evalBlockIn :: Int -> String -> T.Text
evalBlockIn n out =
  let marker = T.pack ("Evaluation[" <> show n <> "]")
      (_, fromHere) = T.breakOn marker (T.pack out)
  in fst (T.breakOn "Evaluation[" (T.drop (T.length marker) fromHere))

-- | The @n@th @Evaluation[n]@ block of what @l4 run@ printed, with any @\r@
-- dropped, so that a result can be matched as @Result:\n  42\n@.
resultIn :: Int -> Output -> T.Text
resultIn n o = evalBlockIn n (filter (/= '\r') o.outStdout)

-- | The result of the @n@th evaluation, from @Result:@ to @Trace:@, without
-- its @Notes:@: what two runs of the same rules in different files can be
-- compared on, since the header names the file and the range, and so does a
-- note (@dl took its default 5 (declared at joined.l4:20:36-37)@). Two
-- runs do not even have the same notes: a default that a section @GIVEN@ gives
-- an IMPORTED rule has no note when the importer reads it (the limit the
-- reference page for @TYPICALLY@ states).
resultBodyIn :: Int -> Output -> T.Text
resultBodyIn n o =
  let body = fst (T.breakOn "Trace:" (snd (T.breakOn "Result:" (resultIn n o))))
      dropNotes ls = case break (== "Notes:") ls of
        (pre, []) -> pre
        -- the notes are the indented lines under the header; the next section
        -- (a ledger, whose header is not indented) is kept
        (pre, _ : rest) -> pre <> dropWhile (\ l -> T.null l || "  " `T.isPrefixOf` l) rest
  in T.unlines (dropNotes (T.lines body))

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
  evalBlockIn 1 sout `shouldSatisfy` T.isInfixOf "Result:\n  2\n"
  evalBlockIn 3 sout `shouldSatisfy` T.isInfixOf "Result:\n  4\n"
  forM_ messages \m -> do
    evalBlockIn 2 sout `shouldSatisfy` T.isInfixOf (T.pack m)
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

-- | Rules for the query planners, one of which reads a helper it imports.
queryPlanDeclineDir :: FilePath
queryPlanDeclineDir = fixtureDir </> "refuse-queryplan"

-- | doc/test-docs.sh's check of what @l4 run@ printed, relative to @jl4/@.
checkRunOutputScript :: FilePath
checkRunOutputScript = "../doc/check-l4-run-output.sh"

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

bilingualFramesRegionFixture :: FilePath
bilingualFramesRegionFixture = fixtureDir </> "bilingual-frames-region.l4"

langTagCaseFixture :: FilePath
langTagCaseFixture = fixtureDir </> "lang-tag-case.l4"

traceOverflowFixture, traceLoopFixture :: FilePath
traceOverflowFixture = fixtureDir </> "trace-overflow.l4"
traceLoopFixture     = fixtureDir </> "trace-loop.l4"

nlgPromissorySource, nlgPromissoryGolden, nlgShowcaseSource, nlgShowcaseGolden :: FilePath
nlgPromissorySource = "examples/legal/promissory-note.l4"
nlgPromissoryGolden = "examples/legal/tests/promissory-note.nlg.golden"
nlgShowcaseSource   = "examples/legal/directive-showcase.l4"
nlgShowcaseGolden   = "examples/legal/tests/directive-showcase.nlg.golden"

----------------------------------------------------------------------------
-- Fixtures
----------------------------------------------------------------------------

bilingualFixture :: FilePath
bilingualFixture = fixtureDir </> "bilingual.l4"

bilingualFramesFixture :: FilePath
bilingualFramesFixture = fixtureDir </> "bilingual-frames.l4"

-- | Eight shapes whose @l4 state-graph@ caption said something false in
-- September 2026, each cut down to the four or five lines that draw it.
--
-- It is a CLI fixture and not a corpus example because NO golden captures
-- state-graph DOT output — measured 2026-09-22,
-- @grep -rl digraph jl4\/examples --include=*.golden@ is empty — so a corpus
-- file would pin the type checker on these rules and nothing about the
-- drawing. @tests-cli\/fixtures@ is also in no goldened glob
-- (@jl4\/tests\/Main.hs@\'s list, kept in step by
-- @etc\/check-corpus-goldens.mjs@), so it ships no @tests\/@ directory.
captionFixture :: FilePath
captionFixture = fixtureDir </> "state-graph-captions.l4"

-- | A rule that hands over to a rule whose body is a @CONSIDER@ over an input
-- the first act bound, a second @CONSIDER@ with a constructor that has a field
-- and an @OTHERWISE@, and a boolean @CONSIDER@ that is no rule. A CLI fixture
-- for the reason 'captionFixture' is one.
considerFixture :: FilePath
considerFixture = fixtureDir </> "state-graph-consider.l4"

-- | A decision and a CONSIDER that sends the process back to it. See the fixture.
loopBackFixture :: FilePath
loopBackFixture = fixtureDir </> "bpmn-loop-back.l4"

-- | A CONSIDER with an arm shadowed by an earlier arm. See the fixture.
shadowedFixture :: FilePath
shadowedFixture = fixtureDir </> "state-graph-consider-shadowed.l4"

-- | Rules named like a state graph's own start state: see the fixtures. A rule
-- is handed over to by identity, and not because a state shares its name.
rootInitialFixture, rootInitialOnlyFixture, rootAndLoopFixture :: FilePath
rootInitialFixture = fixtureDir </> "bpmn-root-initial.l4"
rootInitialOnlyFixture = fixtureDir </> "bpmn-root-initial-only.l4"
rootAndLoopFixture = fixtureDir </> "bpmn-root-and-loop.l4"

-- | A rule that starts a process and a @CONSIDER@ rule it hands over to: two
-- regulative rules, one of which no other rule reaches. See the fixture.
considerRootFixture :: FilePath
considerRootFixture = fixtureDir </> "state-graph-consider-root.l4"

-- | A module whose first line is an annotation this version does not know.
-- A CLI fixture because what is under test is the exit status and the one
-- diagnostic the command prints.
unknownAnnotationFixture :: FilePath
unknownAnnotationFixture = fixtureDir </> "unknown-annotation.l4"

-- | `l4 batch` over a module with a misspelt @\@export@: one beside a correct
-- @\@export@, and one alone. Batch shows no checker warnings, so the lexer's
-- (an annotation line this version ignores) is said on stderr by the command
-- itself; without that, the second reads "no @export functions found" and
-- nothing says why.
batchIgnoredAnnotation, batchIgnoredAnnotationOnly, batchIgnoredAnnotationJson :: FilePath
batchIgnoredAnnotation     = fixtureDir </> "batch-ignored-annotation.l4"
batchIgnoredAnnotationOnly = fixtureDir </> "batch-ignored-annotation-only.l4"
batchIgnoredAnnotationJson = fixtureDir </> "batch-ignored-annotation.json"

-- | A module whose first line is @\@lang@ with no language after it: a KNOWN
-- annotation that does not have the form it needs. Ignored with a warning, as
-- an unknown one is, and not a lexer error.
malformedLangFixture :: FilePath
malformedLangFixture = fixtureDir </> "malformed-lang.l4"

-- | Typechecks cleanly, then THROWS when its @#EVAL@ is evaluated.
evalCrashFixture :: FilePath
evalCrashFixture = fixtureDir </> "eval-crash.l4"

-- | One @#EVAL@ and one @#EVALTRACE@ over the same call: the "Trace:" section
-- of @l4 run@ must show a trace under the second and say none was captured
-- under the first.
runEvalTraceFixture :: FilePath
runEvalTraceFixture = fixtureDir </> "run-evaltrace.l4"

runEvalTraceImporterFixture :: FilePath
runEvalTraceImporterFixture = fixtureDir </> "run-evaltrace-importer.l4"

-- | A @#TRACE@ whose act lands before its @AFTER@ window opens: a nullity the
-- run REPORTS (EVERY-EACH-QUANTIFIER-SPEC §5.1.2, R-X6) beside a live residual.
earlyActFixture :: FilePath
earlyActFixture = fixtureDir </> "early-act.l4"

-- | Two multi-clause groups, for how @l4 render@ and a trace name their parts.
multiClauseRenderFixture :: FilePath
multiClauseRenderFixture = fixtureDir </> "multi-clause-render.l4"

-- | Calls and constructions that leave out a @TYPICALLY@ default, each beside
-- a twin that writes the value, for how @l4 render@ marks a value the checker
-- added in a field list and a table cell. The second is a default taken at the
-- root of a section @GIVEN@, which @l4 nlg@ does not mark.
renderDefaultMarkFixture, renderDefaultMarkRootFixture :: FilePath
renderDefaultMarkFixture     = fixtureDir </> "render-default-mark.l4"
renderDefaultMarkRootFixture = fixtureDir </> "render-default-mark-root.l4"

-- | A record declared under a section heading and decoded by the rules
-- (@JSONDECODE@): how the entry in @presumed@ names it. The first three are in
-- one file; the last two are an IMPORTED record, which the entry names bare.
batchTyDecodeSpelling, batchTyDecodeTwoSections, batchTyDecodeHeading, batchTyDecodeImport, batchTyDecodeJson :: FilePath
batchTyDecodeSpelling    = fixtureDir </> "batch-typically-decode-spelling.l4"
batchTyDecodeTwoSections = fixtureDir </> "batch-typically-decode-two-sections.l4"
batchTyDecodeHeading     = fixtureDir </> "batch-typically-decode-heading.l4"
batchTyDecodeImport      = fixtureDir </> "batch-typically-decode-import.l4"
batchTyDecodeJson        = fixtureDir </> "batch-typically-decode.json"

-- | @T WITHAL@ on a record with no fields, as a rule's whole body, as an
-- argument and as the value of a field: how @l4 render@ and @l4 nlg@ read it.
renderEmptyRecordFixture :: FilePath
renderEmptyRecordFixture = fixtureDir </> "render-empty-record.l4"

-- | Typechecks cleanly; every @#ASSERT@ in it RAISES instead of deciding.
assertRaisesFixture :: FilePath
assertRaisesFixture = fixtureDir </> "assert-raises.l4"

-- | REFUSE: a determinate non-answer. @l4 run@ exits 0 on it, and @--json@
-- gives it its own kind rather than folding it into a value or an error.
refuseRunFixture :: FilePath
refuseRunFixture = fixtureDir </> "refuse-run.l4"

-- | An @export whose helper refuses for one row and answers for the next.
refuseBatchFixture, refuseBatchJson :: FilePath
refuseBatchFixture = fixtureDir </> "refuse-batch.l4"
refuseBatchJson    = fixtureDir </> "refuse-batch.json"

-- | Typechecks cleanly; both @#ASSERT@s are on a bare assumed BOOLEAN — one
-- polarity raises, the other reduces to the symbolic term without raising.
assertAssumedFixture :: FilePath
assertAssumedFixture = fixtureDir </> "assert-assumed.l4"

-- | Typechecks cleanly; one @#EVAL@ whose result is a bare assumed BOOLEAN.
evalAssumedFixture :: FilePath
evalAssumedFixture = fixtureDir </> "eval-assumed.l4"

-- | Typechecks cleanly; one @#EVAL@ decided whatever its input is, and one
-- that waits on two.
evalUndeterminedFixture :: FilePath
evalUndeterminedFixture = fixtureDir </> "eval-undetermined.l4"

evalAliasLoopFixture, evalAliasLoopListFixture, evalAliasCycleFixture :: FilePath
evalAliasLoopFixture     = fixtureDir </> "eval-alias-loop.l4"
evalAliasLoopListFixture = fixtureDir </> "eval-alias-loop-list.l4"
evalAliasCycleFixture    = fixtureDir </> "eval-alias-cycle.l4"

-- | A module that declares @\@lang en@, which a module that declares nothing
-- already is; and one that declares @en@ and then @he@, so is not redundant.
langEnHintFixture, langEnThenHeFixture :: FilePath
langEnHintFixture   = fixtureDir </> "lang-en-hint.l4"
langEnThenHeFixture = fixtureDir </> "lang-en-then-he.l4"

-- | A module with BOTH a redundant @\@lang en@ and an annotation this version
-- ignores. The two diagnostics are made side by side in the same rule; each is
-- said once, the hint stays a hint, and the ignored annotation stays the
-- module's only warning.
langEnAndUnknownFixture :: FilePath
langEnAndUnknownFixture = fixtureDir </> "lang-en-and-unknown-annotation.l4"

-- | Typechecks cleanly; one @#ASSERT@ holds and one evaluates to FALSE.
assertFailsFixture :: FilePath
assertFailsFixture = fixtureDir </> "assert-fails.l4"

breachTraceFixture, breachInputsFixture :: FilePath
breachTraceFixture  = fixtureDir </> "breach-trace.l4"
breachInputsFixture = fixtureDir </> "breach-inputs.json"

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

batchEligFixture, batchDataJson, batchDataCsv, batchMixedJson :: FilePath
batchEligFixture = fixtureDir </> "batch-elig.l4"
batchDataJson    = fixtureDir </> "batch-data.json"
batchDataCsv     = fixtureDir </> "batch-data.csv"
batchMixedJson   = fixtureDir </> "batch-mixed.json"

batchMixfixSharedHead, batchMixfixSharedHeadJson :: FilePath
batchMixfixSharedHead     = fixtureDir </> "batch-mixfix-shared-head.l4"
batchMixfixSharedHeadJson = fixtureDir </> "batch-mixfix-shared-head.json"

-- | The same two operators in a file that is imported: the printer cannot tell
-- them apart by a stamp from the module being printed.
batchMixfixSharedHeadImported, batchMixfixSharedHeadImportedRules, batchMixfixSharedHeadImportedJson :: FilePath
batchMixfixSharedHeadImported      = fixtureDir </> "batch-mixfix-shared-head-imported.l4"
batchMixfixSharedHeadImportedRules = fixtureDir </> "batch-mixfix-shared-head-imported-rules.l4"
batchMixfixSharedHeadImportedJson  = fixtureDir </> "batch-mixfix-shared-head-imported.json"

-- | Multi-clause groups whose compiled form, printed, met a drafter's name
-- (review of legalese/l4-ide#545); see the fixtures.
batchClauses, batchClausesCapture, batchClausesColours, batchClausesBooleans :: FilePath
batchClauses         = fixtureDir </> "batch-multi-clause.l4"
batchClausesCapture  = fixtureDir </> "batch-multi-clause-capture.l4"
batchClausesColours  = fixtureDir </> "batch-multi-clause-colours.json"
batchClausesBooleans = fixtureDir </> "batch-multi-clause-booleans.json"

-- | Groups whose clauses, printed from the source text, meant something
-- else in the printed module (review of legalese/l4-ide#545, round 2).
batchClausesDitto, batchClausesDittoHead, batchClausesFixity, batchClausesTabs, batchClausesString, batchClausesB, batchClausesCatchAll :: FilePath
batchClausesCatchAll  = fixtureDir </> "batch-multi-clause-catch-all.l4"
batchClausesDitto     = fixtureDir </> "batch-multi-clause-ditto.l4"
batchClausesDittoHead = fixtureDir </> "batch-multi-clause-ditto-head.l4"
batchClausesFixity    = fixtureDir </> "batch-multi-clause-fixity.l4"
batchClausesTabs      = fixtureDir </> "batch-multi-clause-tabs.l4"
batchClausesString    = fixtureDir </> "batch-multi-clause-string.l4"
batchClausesB         = fixtureDir </> "batch-multi-clause-b.json"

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
batchEitherFixture, batchEitherJson, batchEitherBoxedJson :: FilePath
batchEitherFixture = fixtureDir </> "batch-either.l4"
batchEitherJson = fixtureDir </> "batch-either.json"
batchEitherBoxedJson = fixtureDir </> "batch-either-boxed.json"

-- | A CSV with columns no input declares, run against 'batchEligFixture'.
batchUndeclaredColumnCsv :: FilePath
batchUndeclaredColumnCsv = fixtureDir </> "batch-undeclared-column.csv"

-- | Payloads the wrapper has to carry to the rule and back unchanged, echoed
-- through 'batchCodeFixture'.
batchEscapeRoundtripJson :: FilePath
batchEscapeRoundtripJson = fixtureDir </> "batch-escape-roundtrip.json"

-- | Cases that send text for a NUMBER or BOOLEAN input (@"25"@, @"false"@) or a
-- CSV cell for a STRING input, run against 'batchEligFixture' and
-- 'batchCodeFixture'.
batchDeclaredStringsJson, batchDeclaredStringsYaml, batchDeclaredStringCellsCsv, batchDeclaredBadNumberJson, batchDeclaredNumberForStringJson :: FilePath
batchDeclaredStringsJson           = fixtureDir </> "batch-declared-strings.json"
batchDeclaredStringsYaml           = fixtureDir </> "batch-declared-strings.yaml"
batchDeclaredStringCellsCsv        = fixtureDir </> "batch-declared-string-cells.csv"
batchDeclaredBadNumberJson         = fixtureDir </> "batch-declared-bad-number.json"
batchDeclaredNumberForStringJson   = fixtureDir </> "batch-declared-number-for-string.json"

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
-- cases for each; and two CSV files that cannot be read.
batchSynonym, batchSynonymYearJson, batchSynonymFlagJson, batchSynonymYearCsv, batchSynonymFlagCsv
  , batchCsvBadQuote, batchCsvEmpty, batchCsvOpenQuoteEof, batchCsvOpenQuoteMid, batchCsvOpenQuoteCrlf
  , batchCsvOpenQuoteDoubled, batchCsvOpenQuoteHeader, batchCsvQuoteClosesAtEof :: FilePath
batchSynonym         = fixtureDir </> "batch-synonym.l4"
batchSynonymYearJson = fixtureDir </> "batch-synonym-year.json"
batchSynonymFlagJson = fixtureDir </> "batch-synonym-flag.json"
batchSynonymYearCsv  = fixtureDir </> "batch-synonym-year.csv"
batchSynonymFlagCsv  = fixtureDir </> "batch-synonym-flag.csv"
batchCsvBadQuote     = fixtureDir </> "batch-csv-bad-quote.csv"
batchCsvEmpty        = fixtureDir </> "batch-csv-empty.csv"
batchCsvOpenQuoteEof     = fixtureDir </> "batch-csv-open-quote-eof.csv"
batchCsvOpenQuoteMid     = fixtureDir </> "batch-csv-open-quote-mid.csv"
batchCsvOpenQuoteCrlf    = fixtureDir </> "batch-csv-open-quote-crlf.csv"
batchCsvOpenQuoteDoubled = fixtureDir </> "batch-csv-open-quote-doubled.csv"
batchCsvOpenQuoteHeader  = fixtureDir </> "batch-csv-open-quote-header.csv"
batchCsvQuoteClosesAtEof = fixtureDir </> "batch-csv-quote-closes-at-eof.csv"

-- | A choice type with one constructor that has a field and one that has
-- none. Only the second can be given as JSON input; every other value is
-- refused by name rather than passed on as NOTHING or as itself
-- (smucclaw/l4-ide#1012).
batchChoiceFixture, batchChoiceJson :: FilePath
batchChoiceFixture = fixtureDir </> "batch-choice-input.l4"
batchChoiceJson    = fixtureDir </> "batch-choice-input.json"

batchDatetimeFixture, batchDatetimeIso, batchDatetimeMore, batchDatetimeService, batchDatetimeYear99 :: FilePath
batchDatetimeFixture = fixtureDir </> "batch-datetime-result.l4"
batchDatetimeIso     = fixtureDir </> "batch-datetime-iso.json"
batchDatetimeMore    = fixtureDir </> "batch-datetime-more.json"
batchDatetimeService = fixtureDir </> "batch-datetime-service.json"
batchDatetimeYear99  = fixtureDir </> "batch-datetime-year99.json"

-- A DATETIME read in the document's zone (card Z1b, option B): the same rows in a
-- document with TIMEZONE IS "Asia/Singapore", in one with none, and in one in
-- America/Chicago, where a clock time can be skipped or occur twice.
batchZoneSingapore, batchZoneNone, batchZoneChicago, batchZoneRows, batchZoneChicagoRows :: FilePath
batchZoneSingapore   = fixtureDir </> "batch-datetime-zone-hour.l4"
batchZoneNone        = fixtureDir </> "batch-datetime-zone-hour-none.l4"
batchZoneChicago     = fixtureDir </> "batch-datetime-zone-hour-chicago.l4"
batchZoneRows        = fixtureDir </> "batch-datetime-zone-rows.json"
batchZoneChicagoRows = fixtureDir </> "batch-datetime-zone-chicago.json"

batchDateWithTimeFixture, batchDateWithTimeJson :: FilePath
batchDateWithTimeFixture = fixtureDir </> "batch-date-with-time.l4"
batchDateWithTimeJson    = fixtureDir </> "batch-date-with-time.json"

batchTimeWithZoneFixture, batchTimeWithZoneJson :: FilePath
batchTimeWithZoneFixture = fixtureDir </> "batch-time-with-zone.l4"
batchTimeWithZoneJson    = fixtureDir </> "batch-time-with-zone.json"

batchEitherInputFixture, batchEitherInputJson :: FilePath
batchEitherInputFixture = fixtureDir </> "batch-either-input.l4"
batchEitherInputJson    = fixtureDir </> "batch-either-input.json"

batchEitherMaybeFixture, batchEitherMaybeJson :: FilePath
batchEitherMaybeFixture = fixtureDir </> "batch-either-maybe.l4"
batchEitherMaybeJson    = fixtureDir </> "batch-either-maybe.json"

batchEnumValidateFixture, batchEnumValidateJson :: FilePath
batchEnumValidateFixture = fixtureDir </> "batch-enum-validate.l4"
batchEnumValidateJson    = fixtureDir </> "batch-enum-validate.json"

-- | A choice type declared under a § section (smucclaw/l4-ide#947).
batchSectionEnumFixture, batchSectionEnumJson :: FilePath
batchSectionEnumFixture = fixtureDir </> "batch-section-enum.l4"
batchSectionEnumJson    = fixtureDir </> "batch-section-enum.json"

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

-- | An @export reading a module-level ASSUME: directly, or only through a
-- helper it calls. The rows either supply the ASSUME (@x@) or omit it.
batchAssumeDirectFixture, batchAssumeHelperFixture, batchAssumeFullJson, batchAssumeMissingJson :: FilePath
batchAssumeDirectFixture = fixtureDir </> "batch-assume-direct.l4"
batchAssumeHelperFixture = fixtureDir </> "batch-assume-helper.l4"
batchAssumeFullJson      = fixtureDir </> "batch-assume-full.json"
batchAssumeMissingJson   = fixtureDir </> "batch-assume-missing.json"

-- | @TYPICALLY@ defaults in @l4 batch@ (W3 of
-- @specs\/todo\/TYPICALLY-ONE-BEHAVIOUR-SPEC.md@). No golden captures batch
-- output, so these are the guard; the S-numbers in the tests are the success
-- criteria the W2+W3 slice was given.
batchTySection, batchTyRule, batchTyRecord, batchTyMaybe, batchTyImported, batchTyImportedTypes
  , batchTyOneCol, batchTyTwo, batchTyString, batchTyOwnDecode, batchTyEnum, batchTyExact :: FilePath
batchTySection = fixtureDir </> "batch-typically-section.l4"
batchTyRule    = fixtureDir </> "batch-typically-rule.l4"
batchTyRecord  = fixtureDir </> "batch-typically-record.l4"
batchTyMaybe   = fixtureDir </> "batch-typically-maybe.l4"
batchTyImported      = fixtureDir </> "batch-typically-imported.l4"
batchTyImportedTypes = fixtureDir </> "batch-typically-config-types.l4"
batchTyOneCol        = fixtureDir </> "batch-typically-onecol.l4"
batchTyTwo           = fixtureDir </> "batch-typically-two.l4"
batchTyString        = fixtureDir </> "batch-typically-string.l4"
batchTyOwnDecode     = fixtureDir </> "batch-typically-own-decode.l4"
batchTyEnum          = fixtureDir </> "batch-typically-enum.l4"
batchTyExact         = fixtureDir </> "batch-typically-exact.l4"

batchTyOmitted, batchTySupplied, batchTyNull, batchTyUnread, batchTyYaml
  , batchTyNoCol, batchTyEmpty, batchTyRecordJson, batchTyMaybeCsv, batchTyImportedJson
  , batchTyOneColCsv, batchTyEmptyRow, batchTyUncertain
  , batchTyBomCsv, batchTyCrlfCsv, batchTyStringCsv, batchTyOwnDecodeJson, batchTyEnumJson, batchTyExactJson
  , batchTyRaggedCsv, batchTyTypoCsv, batchTyTypoJson, batchTyRecordTypoJson, batchTyRecordEmptyJson :: FilePath
batchTyOmitted    = fixtureDir </> "batch-typically-omitted.json"
batchTySupplied   = fixtureDir </> "batch-typically-supplied.json"
batchTyNull       = fixtureDir </> "batch-typically-null.json"
batchTyUnread     = fixtureDir </> "batch-typically-unread.json"
batchTyYaml       = fixtureDir </> "batch-typically-omitted.yaml"
batchTyNoCol      = fixtureDir </> "batch-typically-nocol.csv"
batchTyEmpty      = fixtureDir </> "batch-typically-empty.csv"
batchTyRecordJson = fixtureDir </> "batch-typically-record.json"
batchTyMaybeCsv   = fixtureDir </> "batch-typically-maybe.csv"
batchTyImportedJson = fixtureDir </> "batch-typically-imported.json"
batchTyOneColCsv    = fixtureDir </> "batch-typically-onecol.csv"
batchTyEmptyRow     = fixtureDir </> "batch-typically-emptyrow.json"
batchTyUncertain    = fixtureDir </> "batch-typically-uncertain.json"
batchTyBomCsv        = fixtureDir </> "batch-typically-bom.csv"
batchTyCrlfCsv       = fixtureDir </> "batch-typically-crlf.csv"
batchTyStringCsv     = fixtureDir </> "batch-typically-string.csv"
batchTyOwnDecodeJson = fixtureDir </> "batch-typically-own-decode.json"
batchTyEnumJson      = fixtureDir </> "batch-typically-enum.json"
batchTyExactJson     = fixtureDir </> "batch-typically-exact.json"
batchTyRaggedCsv     = fixtureDir </> "batch-typically-ragged.csv"
batchTyTypoCsv       = fixtureDir </> "batch-typically-typo.csv"
batchTyTypoJson      = fixtureDir </> "batch-typically-typo.json"
batchTyRecordTypoJson  = fixtureDir </> "batch-typically-record-typo.json"
batchTyRecordEmptyJson = fixtureDir </> "batch-typically-record-empty.json"

-- | @TYPICALLY@ taken at a NAMED site inside the rules (W4, W5): the exported
-- rule's own input has the spelling of the one the inner rule leaves out.
batchTyNamed, batchTyNamedJson :: FilePath
batchTyNamed     = fixtureDir </> "batch-typically-named.l4"
batchTyNamedJson = fixtureDir </> "batch-typically-named.json"

-- | @T WITHAL@ (T1 of @specs\/todo\/TYPICALLY-ONE-BEHAVIOUR-SPEC.md@, ARCHAISM,
-- ruled 2026-10-09): over @l4 batch@, and across an @IMPORT@.
batchWithal, batchWithalJson, withalImportMissing, withalImportMissingDef, withalTypeName :: FilePath
batchWithal            = fixtureDir </> "batch-withal.l4"
batchWithalJson        = fixtureDir </> "batch-withal.json"
withalImportMissing    = fixtureDir </> "withal-import-missing.l4"
withalImportMissingDef = fixtureDir </> "withal-import-missing-def.l4"
withalTypeName         = fixtureDir </> "withal-type-name.l4"

-- | The same, for defaults whose value is a bare constructor (TRUE, FALSE, an
-- enum value), which share a cell with every other use of it unless the checker's
-- added argument is given a cell of its own.
batchTyCtors, batchTyCtorsJson :: FilePath
batchTyCtors     = fixtureDir </> "batch-typically-named-constructors.l4"
batchTyCtorsJson = fixtureDir </> "batch-typically-named-constructors.json"

-- | The name @presumed@ gives a default taken at a named site: the rule's own,
-- as declared, whatever the site called it.
batchTyLabels, batchTyLabelsJson :: FilePath
batchTyLabels     = fixtureDir </> "batch-typically-named-labels.l4"
batchTyLabelsJson = fixtureDir </> "batch-typically-named-labels.json"

-- | Two declarations of one name, each with a @TYPICALLY@ default, under
-- different headings (rules, then records), and the two cases a heading cannot
-- tell apart: top-level rules of two imported files, and @WHERE@ locals.
batchTyCollideSecImport, batchTyCollideSecImportA, batchTyCollideSecImportB, batchTyCollideWhereTop, batchTyCollideSections, batchTyCollideSpaced, batchTyCollideDotted, batchTyCollideTopmix, batchTyCollideTopmixJson, batchTyCollideRecords, batchTyCollideImport, batchTyCollideImportA, batchTyCollideImportB, batchTyCollideWhere, batchTyCollideJson, batchTyCollideRowsJson :: FilePath
batchTyCollideSections = fixtureDir </> "batch-typically-collide-sections.l4"
batchTyCollideSpaced   = fixtureDir </> "batch-typically-collide-spaced.l4"
batchTyCollideDotted   = fixtureDir </> "batch-typically-collide-dotted.l4"
batchTyCollideSecImport  = fixtureDir </> "batch-typically-collide-secimport.l4"
batchTyCollideSecImportA = fixtureDir </> "batch-typically-collide-secimport-a.l4"
batchTyCollideSecImportB = fixtureDir </> "batch-typically-collide-secimport-b.l4"
batchTyCollideWhereTop   = fixtureDir </> "batch-typically-collide-wheretop.l4"
batchTyCollideTopmix   = fixtureDir </> "batch-typically-collide-topmix.l4"
batchTyCollideTopmixJson = fixtureDir </> "batch-typically-collide-topmix.json"
batchTyCollideRecords  = fixtureDir </> "batch-typically-collide-records.l4"
batchTyCollideImport   = fixtureDir </> "batch-typically-collide-import.l4"
batchTyCollideImportA  = fixtureDir </> "batch-typically-collide-import-a.l4"
batchTyCollideImportB  = fixtureDir </> "batch-typically-collide-import-b.l4"
batchTyCollideWhere    = fixtureDir </> "batch-typically-collide-where.l4"
batchTyCollideJson     = fixtureDir </> "batch-typically-collide.json"
batchTyCollideRowsJson = fixtureDir </> "batch-typically-collide-rows.json"

-- | A named site whose callee is an overload that the written inputs settle by
-- their types: the one rule that fits takes its default (decision O3).
batchTyOverload, batchTyOverloadJson :: FilePath
batchTyOverload     = fixtureDir </> "batch-typically-overload.l4"
batchTyOverloadJson = fixtureDir </> "batch-typically-overload.json"

-- | A file that keeps a @#TRACE@: it runs once per row, ahead of the row's own
-- directive, and the default its event's party takes is not the row's.
batchTyDirective, batchTyDirectiveSupplied, batchTyDirectiveOmitted :: FilePath
batchTyDirective         = fixtureDir </> "batch-typically-directive.l4"
batchTyDirectiveSupplied = fixtureDir </> "batch-typically-directive-supplied.json"
batchTyDirectiveOmitted  = fixtureDir </> "batch-typically-directive-omitted.json"

-- | The @output@ result and @presumed@ list of one batch envelope.
resultAndPresumed :: Value -> (Maybe Value, Maybe Value)
resultAndPresumed env =
  ( case objField env "output" of
      Just (Array rs) | [r] <- toList rs -> objField r "result"
      _                                  -> Nothing
  , objField env "presumed"
  )

presumedOf :: [String] -> Maybe Value
presumedOf = Just . Array . foldr (\ x acc -> pure (String (T.pack x)) <> acc) mempty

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

-- | A JSON array field's elements, if the field is an array.
arrayField :: Value -> String -> Maybe [Value]
arrayField v k = case objField v k of
  Just (Array a) -> Just (toList a)
  _              -> Nothing

-- | Count non-blank lines (each NDJSON row is one line).
nonBlankLines :: String -> Int
nonBlankLines = length . filter (not . all (`elem` (" \t\r" :: String))) . lines

batchEscapeFixture, batchEscapeInput, evalTraceFixture, evalTraceLineBreakFixture, traceDefaultFixture, runDefaultFixture :: FilePath
batchEscapeFixture = fixtureDir </> "batch-escape.l4"
batchEscapeInput   = fixtureDir </> "batch-escape-input.json"
evalTraceFixture   = fixtureDir </> "evaltrace.l4"
evalTraceLineBreakFixture = fixtureDir </> "evaltrace-line-break.l4"
traceDefaultFixture = fixtureDir </> "trace-default.l4"
runDefaultFixture = fixtureDir </> "run-default.l4"

-- | A trace cut off at its display limit before the step that read a default.
traceDefaultTruncatedFixture :: FilePath
traceDefaultTruncatedFixture = fixtureDir </> "trace-default-truncated.l4"

-- | A directory with one module whose assertions read @TYPICALLY@ defaults, and
-- the encoding skill's self-check that counts them from the text of @l4 run@.
-- The tests run from the package directory, so the repository root is above it.
checkShFixtureDir, checkShScript :: FilePath
checkShFixtureDir = fixtureDir </> "check-sh"
checkShScript     = ".." </> "skills" </> "encoding-a-subject" </> "assets" </> "check.sh"

-- The fixture for the "@desc attachment to WHERE/LET bindings" describe.
descAttachmentFixture :: FilePath
descAttachmentFixture    = fixtureDir </> "desc-attachment.l4"

-- | Split a string where a needle first occurs: what is before it, and the rest
-- from the needle on (the rest is empty when the needle does not occur).
breakOn :: String -> String -> (String, String)
breakOn needle = go []
 where
  go acc [] = (reverse acc, [])
  go acc s@(c : rest)
    | needle `isPrefixOf` s = (reverse acc, s)
    | otherwise             = go (c : acc) rest

-- | How many (possibly overlapping) times a needle occurs in a haystack.
countInfix :: String -> String -> Int
countInfix needle = go
 where
  go [] = 0
  go s@(_ : rest) = (if needle `isPrefixOf` s then 1 else 0) + go rest

-- Import-cycle fixtures (entry points of small multi-file rings) and a clean
-- multi-file import used as a guard against the cycle check over-firing.
cycle3Entry, cycle2Entry, selfImportEntry, cleanImportEntry :: FilePath
cycle3Entry      = fixtureDir </> "cycle3"     </> "cyca.l4"
cycle2Entry      = fixtureDir </> "cycle2"     </> "dua.l4"
selfImportEntry  = fixtureDir </> "selfimport" </> "solo.l4"
cleanImportEntry = fixtureDir </> "imports-ok" </> "main.l4"

-- Diamond whose bottom module (d.l4) has a type error: top imports a, b and d;
-- a and b import d. Regression fixture for smucclaw/l4-ide#1008.
dupDiagDiamondEntry :: FilePath
dupDiagDiamondEntry = fixtureDir </> "dup-diag-diamond" </> "top.l4"

-- Diamond over the embedded-library fallback (issue #906): main imports two
-- embedded siblings that share the embedded 'daydate' bottom.
embeddedDiamondEntry :: FilePath
embeddedDiamondEntry = fixtureDir </> "embedded-diamond" </> "main.l4"

-- LIBRARY-RESOLUTION-SHADOW-SPEC fixtures: a bare `IMPORT prelude` with no
-- project-scoped copy (embedded must win over a poisoned XDG store), and a
-- companion with a project-local prelude override (which must win over the
-- embedded stdlib).
-- The `l4 verify` controls. One positive (a module with real boolean structure
-- and nothing wrong with it) and four negatives, one per finding family.
--
-- The negatives are the load-bearing half. A consistency checker that never
-- fires passes every corpus, so "regcf is clean" only means something if these
-- five files prove the checker is capable of going red — and going red for the
-- REASON claimed, which is why each test asserts the finding KIND and not just
-- the exit code.
verifyCleanFixture, verifyUnsatFixture, verifyDeadBranchFixture, verifyClauseGroupFixture :: FilePath
verifyClauseGroupCallFixture, verifyClauseGroupWhereFixture, verifyClauseTableFixture, verifyClauseGroupMaybeFixture :: FilePath
verifyClauseTableLargeFixture :: FilePath
verifyVacuousGuardFixture, verifySeamFixture, verifyNestedFixture :: FilePath
verifyCleanFixture        = fixtureDir </> "verify-clean.l4"
verifyUnsatFixture        = fixtureDir </> "verify-unsat.l4"
verifyDeadBranchFixture   = fixtureDir </> "verify-dead-branch.l4"
verifyVacuousGuardFixture = fixtureDir </> "verify-vacuous-guard.l4"
verifySeamFixture         = fixtureDir </> "verify-seam.l4"
verifyNestedFixture       = fixtureDir </> "verify-nested.l4"
verifyClauseGroupFixture  = fixtureDir </> "verify-clause-group.l4"
verifyClauseGroupCallFixture = fixtureDir </> "verify-clause-group-call.l4"
verifyClauseGroupWhereFixture = fixtureDir </> "verify-clause-group-where.l4"
verifyClauseTableFixture = fixtureDir </> "verify-clause-table.l4"
verifyClauseGroupMaybeFixture = fixtureDir </> "verify-clause-group-maybe.l4"
verifyClauseTableLargeFixture = fixtureDir </> "verify-clause-table-large.l4"

-- An OR of 22 two-condition ANDs, whose normal form has 2^22 clauses: over
-- --max-nodes, so it is skipped, and the size is told before that normal form
-- is drawn.
verifyWideAlternativesFixture :: FilePath
verifyWideAlternativesFixture = fixtureDir </> "verify" </> "wide-alternatives.l4"

-- A redundant condition is looked for in the rule as written, not in the
-- normal form, which manufactures clauses nobody wrote (smucclaw/l4-ide#1093).
-- The first file is the positive control (nothing redundant, so nothing
-- reported), the second the negatives (each redundant condition reported once,
-- where it is written).
verifyManufacturedClausesFixture, verifyWrittenGuardsFixture :: FilePath
verifyManufacturedClausesFixture = fixtureDir </> "verify-manufactured-clauses.l4"
verifyWrittenGuardsFixture       = fixtureDir </> "verify-written-guards.l4"

-- The dual: an alternative the others already cover, reported where it is
-- written, and the alternatives that must not be.
verifyCoveredAlternativesFixture :: FilePath
verifyCoveredAlternativesFixture = fixtureDir </> "verify-covered-alternatives.l4"

-- A local definition used more than once: one finding nothing deserves, the
-- limit the help states, and the true findings beside it.
verifyDefinitionUsedTwiceFixture :: FilePath
verifyDefinitionUsedTwiceFixture = fixtureDir </> "verify-definition-used-twice.l4"

-- A rule whose requirement is unsatisfiable, kept apart from verify-seam.l4,
-- which the pipeline uses as its control for unreachable-outcome.
verifyUnsatRequirementFixture :: FilePath
verifyUnsatRequirementFixture = fixtureDir </> "verify-unsat-requirement.l4"

-- Conditions under a NOT that a dead branch elsewhere in the rule means, read
-- the other way round, and controls whose dead branch is the condition's own.
verifyDeadBranchElsewhereFixture :: FilePath
verifyDeadBranchElsewhereFixture = fixtureDir </> "verify-dead-branch-elsewhere.l4"

-- Referential transparency (specs/todo/WHERE-INLINING-SPEC.md): a zero-arity
-- WHERE/LET binding is inlined before analysis, so a rule means the same thing
-- however its limbs are named. The recursive file is the termination control.
verifyWhereTransparencyFixture, verifyWhereRecursiveFixture :: FilePath
verifyWhereTransparencyFixture = fixtureDir </> "verify-where-transparency.l4"
verifyWhereRecursiveFixture    = fixtureDir </> "verify-where-recursive.l4"

-- A decision whose body is the literal FALSE or TRUE is a constant, not a
-- finding (smucclaw/l4-ide#1095); the second file holds the rules that read
-- through a constant, and a contradiction written out, which keep their
-- findings.
verifyConstantsFixture, verifyConstantsReadThroughFixture :: FilePath
verifyConstantsFixture            = fixtureDir </> "verify-constants.l4"
verifyConstantsReadThroughFixture = fixtureDir </> "verify-constants-read-through.l4"

-- Two read-through copies of a recursive WHERE local, one per call, with
-- different arguments: two atoms, not one (smucclaw/l4-ide#1013).
verifyRecursiveLocalCopiesFixture :: FilePath
verifyRecursiveLocalCopiesFixture = fixtureDir </> "verify-recursive-local-copies.l4"

-- A ledger read before and after a RECORD: two atoms, not one.
verifyLedgerReadsFixture :: FilePath
verifyLedgerReadsFixture = fixtureDir </> "verify-ledger-reads.l4"

verifyFieldReadsFixture :: FilePath
verifyFieldReadsFixture = fixtureDir </> "verify-field-reads.l4"

-- Reading through calls to other rules (WHERE-INLINING-SPEC.md §9): a call to a
-- boolean DECIDE, in the file or imported, is unfolded before analysis. Each file
-- carries its own control; see its header.
verifyUnfoldCallsFixture, verifyUnfoldImportsFixture, verifyUnfoldRulesFixture :: FilePath
verifyUnfoldRecursiveFixture, verifyUnfoldNamedCallsFixture :: FilePath
verifyUnfoldCallsFixture     = fixtureDir </> "verify-unfold-calls.l4"
verifyUnfoldImportsFixture   = fixtureDir </> "verify-unfold-imports.l4"
verifyUnfoldRulesFixture     = fixtureDir </> "verify-unfold-rules.l4"
verifyUnfoldRecursiveFixture = fixtureDir </> "verify-unfold-recursive.l4"
verifyUnfoldNamedCallsFixture = fixtureDir </> "verify-unfold-named-calls.l4"

-- A rule that may refuse is analysed as any other and MARKED, never listed
-- clean. One file per way a refusal can be in reach of a rule, and the
-- controls: the rule itself, a refusal on one path or in a local definition, a
-- rule that only reads a rule that refuses, a refusal reached through an import,
-- the prelude's TBD, which ruling R7 sets apart (not marked, and warned of,
-- unless another refusal is in reach), a TBD of a file's own, which it does not,
-- a date written with YMD, no refusal at all, and a marked rule beside a real
-- finding. The mixed ones carry the finding's reworded form.
verifyRefuseFixture, verifyRefuseOnePathFixture, verifyRefuseCallsFixture :: FilePath
verifyRefuseImportsFixture, verifyRefuseLibFixture, verifyRefuseNoneFixture, verifyRefuseMixedFixture :: FilePath
verifyRefuseMidFixture, verifyRefuseTwoHopFixture, verifyRefuseQuotedFixture, verifyRefuseOwnTbdFixture :: FilePath
verifyRefuseClausesFixture, verifyRefuseTbdFixture, verifyRefuseTbdLibFixture, verifyRefuseTbdOnlyFixture :: FilePath
verifyRefuseContradictionFixture, verifyRefuseYmdFixture, verifyRefuseAnswersFixture, verifyRefuseNumberFixture :: FilePath
verifyRefuseFixture         = fixtureDir </> "verify-refuse.l4"
verifyRefuseOnePathFixture  = fixtureDir </> "verify-refuse-one-path.l4"
verifyRefuseCallsFixture    = fixtureDir </> "verify-refuse-calls.l4"
verifyRefuseImportsFixture  = fixtureDir </> "verify-refuse-imports.l4"
verifyRefuseLibFixture      = fixtureDir </> "verify-refuse-lib.l4"
verifyRefuseNoneFixture     = fixtureDir </> "verify-refuse-none.l4"
verifyRefuseMixedFixture    = fixtureDir </> "verify-refuse-mixed.l4"
verifyRefuseMidFixture      = fixtureDir </> "verify-refuse-mid.l4"
verifyRefuseTwoHopFixture   = fixtureDir </> "verify-refuse-twohop.l4"
verifyRefuseQuotedFixture   = fixtureDir </> "verify-refuse-quoted.l4"
verifyRefuseOwnTbdFixture   = fixtureDir </> "verify-refuse-own-tbd.l4"
verifyRefuseClausesFixture  = fixtureDir </> "verify-refuse-clauses.l4"
verifyRefuseTbdFixture      = fixtureDir </> "verify-refuse-tbd.l4"
verifyRefuseTbdLibFixture   = fixtureDir </> "verify-refuse-tbd-lib.l4"
verifyRefuseTbdOnlyFixture  = fixtureDir </> "verify-refuse-tbd-only.l4"
verifyRefuseContradictionFixture = fixtureDir </> "verify-refuse-contradiction.l4"
verifyRefuseYmdFixture      = fixtureDir </> "verify-refuse-ymd.l4"
verifyRefuseAnswersFixture   = fixtureDir </> "verify-refuse-answers.l4"
verifyRefuseNumberFixture    = fixtureDir </> "verify-refuse-number.l4"

-- The `l4 nlg` differential pair. These goldens are written by
-- jl4-test's `jl4NlgAnnotationsGolden`, and `l4 nlg` must reproduce them BYTE
-- FOR BYTE — that equality is the whole reason the orchestrator's p7-tnr leg
-- can carry a `differential` oracle instead of reporting NOT-REGENERATED.
-- If this pair ever diverges, p7-tnr silently stops measuring what it says.
nlgRegcfSource, nlgRegcfGolden, nlgWizardSource, nlgWizardGolden :: FilePath
nlgRegcfSource  = "examples/canon/us/regcf/regcf.l4"
nlgRegcfGolden  = "examples/canon/us/regcf/tests/regcf.nlg.golden"
nlgWizardSource = "examples/canon/us/regcf/regcf-wizard.l4"
nlgWizardGolden = "examples/canon/us/regcf/tests/regcf-wizard.nlg.golden"

-- The placement rows for an @nlg on a rule's head, and under a GIVEN list's
-- last input. Its `.nlg.golden` pins the `l4 nlg` columns; `l4 render` has no
-- golden anywhere in the tree, so the tests below are the only thing pinning
-- that the two projections agree (smucclaw/l4-ide#972).
nlgHeadPlacementSource :: FilePath
nlgHeadPlacementSource = "examples/ok/nlg-head-placement.l4"

-- An @nlg on its own line above a rule under a section GIVEN, which has no
-- GIVEN of its own (assumed, not ruled, 2026-11-01, porting legalese/l4-ide#802).
nlgOwnLineSectionGivenFixture :: FilePath
nlgOwnLineSectionGivenFixture = fixtureDir </> "nlg-own-line-section-given.l4"

-- Rules whose meaning a flat rendering would change, one per case.
renderMeaningFixture :: FilePath
renderMeaningFixture = fixtureDir </> "render-meaning.l4"

-- Dates written with a month or a day too large to be one, beside dates that are.
dateLiteralWideFixture :: FilePath
dateLiteralWideFixture = fixtureDir </> "date-literal-wide.l4"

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

-- The constructs unstable has and main does not, which the prose pass ported
-- from legalese/l4-ide#802 had no words for.
renderUnstableConstructsFixture :: FilePath
renderUnstableConstructsFixture = fixtureDir </> "render-unstable-constructs.l4"

-- A rule with no GIVEN of its own whose body calls another rule, under a
-- section GIVEN and named by an #EVAL: a provision, not test data.
renderSectionGivenEvalFixture :: FilePath
renderSectionGivenEvalFixture = fixtureDir </> "render-section-given-eval.l4"

-- A rule that reaches a rule under another section GIVEN by a named call.
sectionGivenBridgeSource :: FilePath
sectionGivenBridgeSource = "examples/ok/section-given-bridge.l4"

-- Rules imported from a file whose section GIVEN has a default, used as operands
-- (smucclaw/l4-ide#1115), and the same where the section GIVEN has none.
sectionGivenImportOperandCall, sectionGivenImportOperandUnset, sectionGivenImportOperandChain :: FilePath
sectionGivenImportOperandCall = "examples/ok/section-given-import-operand-call.l4"
sectionGivenImportOperandUnset = "examples/ok/section-given-import-operand-unset.l4"
sectionGivenImportOperandChain = "examples/ok/section-given-import-operand-chain.l4"

-- Contracts imported from a file whose section GIVEN has a default, used as
-- operands of RAND and ROR (smucclaw/l4-ide#1118); the file they come from, the
-- one that imports it, one that has a section GIVEN of its own, one that
-- imports that, and one whose section GIVEN has no default.
sectionGivenImportContractDef, sectionGivenImportContractCall, sectionGivenImportContractMid, sectionGivenImportContractChain, sectionGivenImportContractUnset :: FilePath
sectionGivenImportContractDef = "examples/ok/section-given-import-contract-def.l4"
sectionGivenImportContractCall = "examples/ok/section-given-import-contract-call.l4"
sectionGivenImportContractMid = "examples/ok/section-given-import-contract-mid.l4"
sectionGivenImportContractChain = "examples/ok/section-given-import-contract-chain.l4"
sectionGivenImportContractUnset = "examples/ok/section-given-import-contract-unset.l4"

-- | @l4 run@ on the files of an import chain joined into ONE file, the first
-- file first and every IMPORT line dropped: the same rules with their section
-- GIVENs beside them, whose answers an importer's must equal.
runJoinedFiles :: FilePath -> [FilePath] -> IO Output
runJoinedFiles bin files = withSystemTempDirectory "l4-joined-files" \dir -> do
  texts <- traverse (fmap TE.decodeUtf8 . BS.readFile) files
  let joined = dir </> "joined.l4"
      withoutImports = filter (not . ("IMPORT " `T.isPrefixOf`)) . T.lines
  BS.writeFile joined (TE.encodeUtf8 (T.unlines (concatMap ((<> [""]) . withoutImports) texts)))
  runL4 bin ["run", joined]

-- | How many evaluations a run printed.
evaluationCount :: Output -> Int
evaluationCount o = T.count "Evaluation[" (T.pack (filter (/= '\r') o.outStdout))

-- A mixfix call whose first operand is itself a call.
renderMixfixOperandFixture :: FilePath
renderMixfixOperandFixture = fixtureDir </> "render-mixfix-operand.l4"

-- Two mixfix calls, nested on the left and on the right.
renderMixfixNestedFixture :: FilePath
renderMixfixNestedFixture = fixtureDir </> "render-mixfix-nested.l4"

-- A section GIVEN's input in a slot of a pattern and of a sentence.
renderSectionGivenBlanksFixture :: FilePath
renderSectionGivenBlanksFixture = fixtureDir </> "render-section-given-blanks.l4"

-- Inputs of several types, and one rule with a Hebrew wording (smucclaw/l4-ide#1156).
renderInputTypesFixture :: FilePath
renderInputTypesFixture = fixtureDir </> "render-input-types.l4"

-- FULFILLED as a result that ends a sentence (smucclaw/l4-ide#1165).
renderFulfilledFixture :: FilePath
renderFulfilledFixture = fixtureDir </> "render-fulfilled.l4"
-- A %slot% that names a constant with an @nlg wording (smucclaw/l4-ide#1142).
renderConstantSlotFixture, renderConstantSlotHebrewFixture :: FilePath
renderConstantSlotFixture       = fixtureDir </> "render-constant-slot.l4"
renderConstantSlotHebrewFixture = fixtureDir </> "render-constant-slot-he.l4"

-- An act's wording, and a lead-in, that name a constant of an imported file
-- (smucclaw/l4-ide#1142, #1152).
renderConstantActFixture, renderConstantActLib :: FilePath
renderConstantActFixture = fixtureDir </> "render-constant-act.l4"
renderConstantActLib     = fixtureDir </> "render-constant-act-lib.l4"

-- An obligation whose action is an input.
regulativeActionParamSource :: FilePath
regulativeActionParamSource = "examples/ok/regulative-action-param-reference.l4"

-- An input's @nlg wording where the input is the condition of an IF or a BRANCH
-- (smucclaw/l4-ide#1143).
renderConditionGlossFixture :: FilePath
renderConditionGlossFixture = fixtureDir </> "render-condition-gloss.l4"

-- An EVERY under RAND and ROR.
everyRandSource :: FilePath
everyRandSource = "examples/ok/every/rand.l4"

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

-- Where #804's slot and operand brackets meet the port's mixfix holes and
-- unstable's ledger and refusal constructs.
renderHoleAndClause :: FilePath
renderHoleAndClause = fixtureDir </> "render-hole-and-clause.l4"

renderLedgerWriteOperand :: FilePath
renderLedgerWriteOperand = fixtureDir </> "render-ledger-write-operand.l4"

-- A rule's @nlg that ends in a comma or a colon, a lead-in (smucclaw/l4-ide#1144).
renderLeadInFixture :: FilePath
renderLeadInFixture = fixtureDir </> "render-lead-in.l4"

-- The same rules, imported.
renderLeadInImporterFixture :: FilePath
renderLeadInImporterFixture = fixtureDir </> "render-lead-in-importer.l4"

-- Which rule a HENCE or LEST belongs to (smucclaw/l4-ide#1068).
lestLayoutRepro, lestLayoutFixture, lestLayoutHanging, lestLayoutHenceAfterLest :: FilePath
lestLayoutRepro = fixtureDir </> "lest-layout-1068.l4"
lestLayoutFixture = fixtureDir </> "lest-layout.l4"
lestLayoutHanging = fixtureDir </> "lest-layout-hanging.l4"
lestLayoutHenceAfterLest = fixtureDir </> "lest-layout-hence-after-lest.l4"

clauseLayoutOutside :: FilePath
clauseLayoutOutside = fixtureDir </> "clause-layout-1074-outside.l4"

clauseLayoutHeadline, clauseLayoutRecord :: FilePath
clauseLayoutHeadline = fixtureDir </> "clause-layout-1074-headline.l4"
clauseLayoutRecord = fixtureDir </> "clause-layout-1074-record.l4"

clauseLayoutSecondLest :: FilePath
clauseLayoutSecondLest = fixtureDir </> "clause-layout-1074-second-lest.l4"

-- An act's constructor with its own @nlg, with and without fields (smucclaw/l4-ide#1152).
renderActWordingFixture :: FilePath
renderActWordingFixture = fixtureDir </> "render-act-wording.l4"

-- Library sentences at a call site, and library aliases used at two types.
nlgLibraryWording, libraryAliasTwoTypes, renderDeepNesting :: FilePath
nlgLibraryWording    = fixtureDir </> "nlg-library-wording.l4"
libraryAliasTwoTypes = fixtureDir </> "library-alias-two-types.l4"
renderDeepNesting = fixtureDir </> "render-deep-nesting.l4"

-- A sentence that leaves an input out on purpose, `%_name%` (smucclaw/l4-ide#1149).
renderAlikeFixture :: FilePath
renderAlikeFixture = fixtureDir </> "render-alike.l4"

-- | The fixtures of the @\@modals@ setting (legalese/l4-ide#1132).
modalWordsPlainRootFixture, modalWordsOwnRootFixture, modalWordsTwoLinesFixture
  , modalWordsMalformedFixture, modalWordsHebrewFixture, modalWordsLibFixture, modalWordsShantFixture :: FilePath
modalWordsPlainRootFixture = fixtureDir </> "modal-words-plain-root.l4"
modalWordsOwnRootFixture = fixtureDir </> "modal-words-own-root.l4"
modalWordsTwoLinesFixture = fixtureDir </> "modal-words-two-lines.l4"
modalWordsMalformedFixture = fixtureDir </> "modal-words-malformed.l4"
modalWordsHebrewFixture = fixtureDir </> "modal-words-hebrew.l4"
modalWordsLibFixture = fixtureDir </> "modal-words-lib.l4"
modalWordsShantFixture = fixtureDir </> "modal-words-shant.l4"

renderOmitInputFixture, renderOmitInputHebrewFixture :: FilePath
renderOmitInputFixture       = fixtureDir </> "render-omit-input.l4"
renderOmitInputHebrewFixture = fixtureDir </> "render-omit-input-he.l4"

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

-- The reference page whose placement table describes that fixture row by row.
-- The test that reads it pins the page, not just the output.
placementReadme :: FilePath
placementReadme = "../doc/reference/syntax/nlg.md"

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

-- | A cases file that holds one object, not an array.
batchSingleObjectJson :: FilePath
batchSingleObjectJson = fixtureDir </> "batch-single-object.json"

-- | Blank CSV cells (T3c): one STRING input that has to be given and one MAYBE
-- STRING input that need not be, and an income column left blank.
batchBlankFixture, batchBlankCsv, batchBlankIncomeCsv :: FilePath
batchBlankFixture   = fixtureDir </> "batch-blank.l4"
batchBlankCsv       = fixtureDir </> "batch-blank.csv"
batchBlankIncomeCsv = fixtureDir </> "batch-blank-income.csv"

-- | CSV cells that carry a quote, a backslash, a tab or a line break.
batchEscapeCellsCsv :: FilePath
batchEscapeCellsCsv = fixtureDir </> "batch-escape-cells.csv"

-- | Run one row through @l4 batch@ and return its result, failing the test
-- unless the row's status is @success@.
batchAnswer :: FilePath -> FilePath -> FilePath -> String -> IO Value
batchAnswer bin file inputs entry = do
  Output code sout serr <- runL4 bin ["batch", file, "-i", inputs, "-e", entry]
  unless (code == ExitSuccess) $
    expectationFailure ("l4 batch exited " ++ show code ++ "\nstdout:\n" ++ sout ++ "\nstderr:\n" ++ serr)
  row <- case lines sout of
    (l : _) -> either (\err -> expectationFailure ("NDJSON parse failed: " ++ err ++ "\n" ++ l) >> error "unreachable")
                      pure (eitherDecode (BSL8.pack l))
    []      -> expectationFailure "l4 batch printed no rows" >> error "unreachable"
  objField row "status" `shouldBe` Just (String "success")
  case objField row "output" of
    Just (Array outs) | (o : _) <- foldr (:) [] outs, Just r <- objField o "result" -> pure r
    other -> expectationFailure ("no result in batch output: " ++ show other) >> error "unreachable"

-- Import-cycle fixtures beside unstable's (cycle3Entry, cycle2Entry,
-- selfImportEntry and cleanImportEntry are defined above): an entry file that
-- imports a ring without being part of it.
cycle3OutsideEntry :: FilePath
cycle3OutsideEntry = fixtureDir </> "cycle3" </> "outside.l4"

-- Multi-file imports that are not rings: one whose imported module only warns,
-- and four that cannot be loaded cleanly: an imported module with a type error,
-- with a syntax error, and with a string that is never closed, and an IMPORT of
-- a module that does not exist. In each of those the entry file is itself fine,
-- and never uses anything from the import. The warning one is a guard against
-- the import check over-firing, as cleanImportEntry is.
warningImportEntry, brokenImportEntry :: FilePath
warningImportEntry = fixtureDir </> "imports-warning" </> "main.l4"
brokenImportEntry  = fixtureDir </> "imports-error"   </> "main.l4"

syntaxImportEntry, lexImportEntry, missingImportEntry :: FilePath
syntaxImportEntry  = fixtureDir </> "imports-syntax"  </> "main.l4"
lexImportEntry     = fixtureDir </> "imports-lex"     </> "main.l4"
missingImportEntry = fixtureDir </> "imports-missing" </> "main.l4"

----------------------------------------------------------------------------
-- Tests
----------------------------------------------------------------------------

-- | Run the suite, or, when the probe variable is set, run as the probe that
-- "CliTest.Extensions" spawns to test the extension hook.
main :: IO ()
main = lookupEnv Extensions.probeEnv >>= maybe runSuite Extensions.probeMain

runSuite :: IO ()
runSuite = do
  bin <- locateL4Binary
  putStrLn ("Using l4 binary: " ++ bin)
  -- Sanity check fixtures exist (test suite must be run from repo root).
  for_ (concat
         [ coreFixtures
         , DmnBpmn.fixtures
         , OpenFisca.fixtures
         , Yscript.fixtures
         , Blawx.fixtures
         , Docassemble.fixtures
         , Catala.fixtures
         , Coverage.fixtures
         , CoverageDates.fixtures
         , CoverageDayNumbers.fixtures
         , Explore.fixtures
         , RunImported.fixtures
         , ArithLayout.fixtures
         , HistoryNote.fixtures
         , SiblingReads.fixtures
         , BreachText.fixtures
         , DatedTrace.fixtures
         , NumberTraceClock.fixtures
         , StampOrder.fixtures
         , TraceOrder.fixtures
         , WithOverride.fixtures
         , DeprecatedTypically.fixtures
         , Budgets.fixtures
         , JsonDecode.fixtures
         , Prove.fixtures
         , BuildIdentity.fixtures
         , Ledger.fixtures
         , Lint.fixtures
         , RecordUpdate.fixtures
         , UnknownNames.fixtures
         , ListExports.fixtures
         , ManyFiles.fixtures
         , AllocationBudget.fixtures
         ]) \fp -> do
    ok <- doesFileExist fp
    unless ok $ do
      putStrLn ("Missing fixture: " ++ fp)
      putStrLn "Run this suite from the repository root (jl4/ is the working directory)."
      exitFailure
  hspec (spec bin)
  where
    for_ xs f = mapM_ f xs

-- | The files the core tests need. Each backend module exports its own
-- 'fixtures' list, and 'main' checks all of them before hspec runs anything.
coreFixtures :: [FilePath]
coreFixtures =
  [ cleanFixture, evalFixture, errorFixture, garbageFixture
  , evalCrashFixture, runEvalTraceFixture, runEvalTraceImporterFixture
  , breachTraceFixture, breachInputsFixture
  , batchRuleOperandsFixture, batchActionArgsFixture, batchActionArgsInputs
  , batchMixfixFixture, batchMixfixRulesFixture, batchMixfixInputs
  , batchMixfixSharedHeadImported, batchMixfixSharedHeadImportedRules, batchMixfixSharedHeadImportedJson
  , batchEligFixture, batchDataJson, batchDataCsv, batchMixedJson
  , batchCodeFixture, batchExponentCsv, batchMaybeFixture, batchMaybeBadJson, batchMaybeTextJson
  , batchIgnoredAnnotation, batchIgnoredAnnotationOnly, batchIgnoredAnnotationJson
  , langEnAndUnknownFixture
  , batchUndeclaredColumnCsv, batchEscapeRoundtripJson
  , batchDeclaredStringsJson, batchDeclaredStringsYaml, batchDeclaredStringCellsCsv
  , batchDeclaredBadNumberJson, batchDeclaredNumberForStringJson
  , batchSynonym, batchSynonymYearJson, batchSynonymFlagJson, batchSynonymYearCsv, batchSynonymFlagCsv
  , batchCsvBadQuote, batchCsvEmpty, batchCsvOpenQuoteEof, batchCsvOpenQuoteMid, batchCsvOpenQuoteCrlf
  , batchCsvOpenQuoteDoubled, batchCsvOpenQuoteHeader, batchCsvQuoteClosesAtEof
  , batchDeclaredText, batchDeclaredTextAnswers, batchDeclaredTextOptional
  , batchDeclaredTextDates, batchDeclaredTextSynonyms
  , batchEscapeFixture, batchEscapeInput, evalTraceFixture, evalTraceLineBreakFixture, traceDefaultFixture, runDefaultFixture
  , batchTySection, batchTyRule, batchTyRecord, batchTyMaybe
  , batchTyImported, batchTyImportedTypes, batchTyImportedJson
  , batchTyOneCol, batchTyTwo, batchTyOneColCsv, batchTyEmptyRow, batchTyUncertain
  , batchTyString, batchTyOwnDecode, batchTyEnum, batchTyExact
  , batchTyBomCsv, batchTyCrlfCsv, batchTyStringCsv, batchTyOwnDecodeJson, batchTyEnumJson, batchTyExactJson
  , batchTyRaggedCsv, batchTyTypoCsv, batchTyTypoJson, batchTyRecordTypoJson, batchTyRecordEmptyJson
  , batchTyOmitted, batchTySupplied, batchTyNull, batchTyUnread, batchTyYaml
  , batchTyNoCol, batchTyEmpty, batchTyRecordJson, batchTyMaybeCsv
  , batchTyNamed, batchTyNamedJson, batchTyCtors, batchTyCtorsJson, batchTyLabels, batchTyLabelsJson
  , batchTyCollideSections, batchTyCollideSpaced, batchTyCollideDotted, batchTyCollideTopmix, batchTyCollideTopmixJson
  , batchTyCollideSecImport, batchTyCollideSecImportA, batchTyCollideSecImportB, batchTyCollideWhereTop
  , batchTyCollideRecords, batchTyCollideImport, batchTyCollideImportA
  , batchTyCollideImportB, batchTyCollideWhere, batchTyCollideJson, batchTyCollideRowsJson
  , batchTyOverload, batchTyOverloadJson
  , batchTyDirective, batchTyDirectiveSupplied, batchTyDirectiveOmitted
  , batchWithal, batchWithalJson, withalImportMissing, withalImportMissingDef, withalTypeName
  , cycle3Entry, cycle2Entry, selfImportEntry, cleanImportEntry
  , cycle3OutsideEntry, warningImportEntry, brokenImportEntry
  , syntaxImportEntry, lexImportEntry, missingImportEntry
  , dupDiagDiamondEntry
  , embeddedDiamondEntry, shadowEmbeddedEntry, shadowSiblingEntry
  , shadowExtraEntry, shadowImporterEntry
  , verifyCleanFixture, verifyUnsatFixture, verifyDeadBranchFixture, verifyClauseGroupFixture
  , verifyClauseGroupCallFixture, verifyClauseGroupWhereFixture, verifyClauseTableFixture, verifyClauseGroupMaybeFixture
  , verifyClauseTableLargeFixture, verifyWideAlternativesFixture
  , verifyManufacturedClausesFixture, verifyWrittenGuardsFixture
  , verifyCoveredAlternativesFixture, verifyDefinitionUsedTwiceFixture, verifyUnsatRequirementFixture
  , verifyDeadBranchElsewhereFixture
  , verifyVacuousGuardFixture, verifySeamFixture, verifyNestedFixture
  , verifyWhereTransparencyFixture, verifyWhereRecursiveFixture
  , verifyConstantsFixture, verifyConstantsReadThroughFixture
  , verifyRecursiveLocalCopiesFixture, verifyLedgerReadsFixture, verifyFieldReadsFixture
  , verifyUnfoldCallsFixture, verifyUnfoldNamedCallsFixture, verifyUnfoldImportsFixture, verifyUnfoldRulesFixture
  , verifyUnfoldRecursiveFixture
  , verifyRefuseFixture, verifyRefuseOnePathFixture, verifyRefuseCallsFixture
  , verifyRefuseImportsFixture, verifyRefuseLibFixture, verifyRefuseNoneFixture, verifyRefuseMixedFixture
  , verifyRefuseMidFixture, verifyRefuseTwoHopFixture, verifyRefuseQuotedFixture, verifyRefuseOwnTbdFixture
  , verifyRefuseClausesFixture, verifyRefuseTbdFixture, verifyRefuseTbdLibFixture, verifyRefuseTbdOnlyFixture
  , verifyRefuseContradictionFixture, verifyRefuseYmdFixture, verifyRefuseAnswersFixture, verifyRefuseNumberFixture
  , nlgRegcfSource, nlgRegcfGolden, nlgWizardSource, nlgWizardGolden
  , nlgPromissorySource, nlgPromissoryGolden, nlgShowcaseSource, nlgShowcaseGolden
  , traceOverflowFixture, traceLoopFixture, langTagCaseFixture, bilingualFramesRegionFixture
  , nlgHeadPlacementSource, placementReadme, nlgOwnLineSectionGivenFixture
  , renderMeaningFixture, dateLiteralWideFixture, renderHouseStyleFixture, nlgOwnLineFixture, renderUnstableConstructsFixture
  , renderBrokenImportFixture, renderBrokenImportLib, renderHebrewWordsFixture
  , renderSectionGivenEvalFixture, sectionGivenBridgeSource
  , sectionGivenImportOperandCall, sectionGivenImportOperandUnset, sectionGivenImportOperandChain
  , sectionGivenImportContractDef, sectionGivenImportContractCall, sectionGivenImportContractMid
  , sectionGivenImportContractChain, sectionGivenImportContractUnset
  , renderMixfixOperandFixture, renderMixfixNestedFixture, renderSectionGivenBlanksFixture, renderInputTypesFixture
  , renderFulfilledFixture
  , renderConstantSlotFixture, renderConstantSlotHebrewFixture
  , renderConstantActFixture, renderConstantActLib
  , regulativeActionParamSource
  , everyRandSource
  , nlgMixfixLocalFixture, nlgMixfixImportFixture, nlgMixfixImportLib, nlgMixfixDocExample
  , nlgMixfixCallFixture, nlgTransTop, nlgTransMid, nlgTransDeep
  , renderConditionGlossFixture
  , nlgOwnerMain, nlgOwnerLib, nlgOwnerOverload, nlgBareReference
  , nlgArithGrouping, nlgArithOperands, renderArithOperands, renderNotScope
  , nlgLibraryWording, libraryAliasTwoTypes, renderDeepNesting
  , renderActWordingFixture
  , slotScope, slotScopeSentence, renderHoleAndClause, renderLedgerWriteOperand
  , renderLeadInFixture
  , clauseLayoutOutside
  , lestLayoutRepro, lestLayoutFixture, lestLayoutHanging, lestLayoutHenceAfterLest
  , clauseLayoutHeadline, clauseLayoutRecord
  , clauseLayoutSecondLest
  , nlgPositionalMain, nlgPositionalLib
  , assertRaisesFixture, assertAssumedFixture, evalAssumedFixture
  , multiClauseRenderFixture
  , renderDefaultMarkFixture, renderDefaultMarkRootFixture, renderEmptyRecordFixture
  , batchTyDecodeSpelling, batchTyDecodeTwoSections, batchTyDecodeHeading, batchTyDecodeImport, batchTyDecodeJson
  , batchClauses, batchClausesCapture, batchClausesColours, batchClausesBooleans
  , batchClausesDitto, batchClausesDittoHead, batchClausesFixity, batchClausesTabs
  , batchClausesString, batchClausesB, batchClausesCatchAll
  , evalUndeterminedFixture
  , evalAliasLoopFixture, evalAliasLoopListFixture, evalAliasCycleFixture
  , refTrailingFixture, batchSingleObjectJson
  , renderOmitInputFixture, renderOmitInputHebrewFixture, renderAlikeFixture
  , modalWordsPlainRootFixture, modalWordsOwnRootFixture, modalWordsTwoLinesFixture
  , modalWordsMalformedFixture, modalWordsHebrewFixture, modalWordsLibFixture, modalWordsShantFixture
  , batchBlankFixture, batchBlankCsv, batchBlankIncomeCsv, batchEscapeCellsCsv
  ]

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
      sout `shouldSatisfy` ("export" `isInfixOf`)
      sout `shouldSatisfy` ("import" `isInfixOf`)
      sout `shouldSatisfy` ("nlg" `isInfixOf`)
      sout `shouldSatisfy` ("verify" `isInfixOf`)
      sout `shouldSatisfy` ("explore" `isInfixOf`)

  -- CLI-SURFACE-SPEC C1: every foreign notation is a subcommand of `export`
  -- or `import`, and those two help screens are the catalogue. The old
  -- top-level verbs are gone, not aliased: an unknown first word is read as a
  -- FILENAME by the bare `l4 FILE` form, so the assertion is that each one
  -- fails, not what it says.
  describe "l4 export / l4 import" $ do
    it "`l4 export --help` lists every format" $ do
      Output code sout _ <- runL4 bin ["export", "--help"]
      code `shouldBe` ExitSuccess
      for_ ["dmn", "dmn-md", "bpmn", "openfisca", "blawx", "catala", "docassemble", "yscript"] \fmt ->
        sout `shouldSatisfy` (("\n  " <> fmt <> " ") `isInfixOf`)

    it "`l4 import --help` lists blawx" $ do
      Output code sout _ <- runL4 bin ["import", "--help"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("\n  blawx " `isInfixOf`)

    it "requires a format" $
      expectFail bin ["export"]

    it "no longer has a top-level verb per backend" $
      for_ ["openfisca", "blawx", "catala", "docassemble", "yscript"] \verb ->
        expectFail bin [verb, "x.l4"]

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

    it "needs the legalese CLI for Legalese Cloud" $
      withSystemTempDirectory "l4-cli-test-empty-path" \emptyPath ->
        expectStderr ["deployments"] (Just [("PATH", emptyPath)]) "l4 install legalese"

    it "won't undeploy without a terminal unless --yes" $
      expectStderr (["undeploy", "anything"] ++ noServer) Nothing "Pass --yes"

  describe "l4 run" $ do
    it "succeeds on a clean file" $
      expectOk bin ["run", cleanFixture] "Checking succeeded."

    -- The line is ignored as a comment is: the file runs and gives its answer.
    it "runs a file with an unknown annotation" $
      expectOk bin ["run", unknownAnnotationFixture] "Result:\n  2\n"

    it "runs a file whose @lang has no language" $
      expectOk bin ["run", malformedLangFixture] "Result:\n  2\n"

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

    -- W11 (R8: "every directive ... names each parameter that took its
    -- default"): a plain #EVAL says which default it took, beside its value,
    -- on both surfaces, and a directive that supplied the value says nothing.
    it "says which TYPICALLY default a directive took, and not when the value was supplied" $ do
      Output code sout _ <- runL4 bin ["run", runDefaultFixture]
      code `shouldBe` ExitSuccess
      -- with its value, which R8's example line has ("alpha took its default 10")
      countInfix "the rate took its default 3 (declared at run-default.l4:" sout `shouldBe` 1
      countInfix "Notes:" sout `shouldBe` 1
      env <- jsonEnvelope bin ["run", runDefaultFixture, "--json"]
      case objField env "results" of
        Just (Array v) -> case toList v of
          [first, second] -> do
            objField first "notes" `shouldSatisfy` (\ n -> case n of
              Just (Array ns) -> length ns == 1
              _               -> False)
            objField second "notes" `shouldBe` Nothing
          other -> expectationFailure ("Expected two results, got " ++ show other)
        other -> expectationFailure ("Expected results array, got " ++ show other)

    -- Review N1 of W11: the encoding skill's check.sh reports "satisfied" and
    -- "failed" counts, which are the deliverable of an encoding, by reading the
    -- text of `l4 run`. A NOTE line makes `l4 run` print the message on the lines
    -- below `Message:` and not on it, and a count that reads only that line
    -- reports an assertion that took a default as neither satisfied nor failed,
    -- at the same exit status. The fixture has both layouts.
    it "is counted by the encoding skill's check.sh whichever line the message sits on" $ do
      mbash  <- findExecutable "bash"
      hasIt  <- doesFileExist checkShScript
      case mbash of
        Just bash | hasIt, Info.os /= "mingw32" -> do
          script  <- makeAbsolute checkShScript
          dir     <- makeAbsolute checkShFixtureDir
          parent  <- getEnvironment
          -- the target is `unstable`: with the default, `main`, the script also
          -- runs a main build over the module and adds its own column, and this
          -- test counts what THIS binary says
          let env = ("L4", bin) : ("L4_TARGET", "unstable")
                      : filter ((`notElem` ["L4", "L4_TARGET"]) . fst) parent
          Output _ sout _ <- runL4In Nothing (Just env) bash [script, dir]
          let rows = [ words l | l <- lines sout, "rates.l4" `isPrefixOf` l ]
          -- errors, satisfied, failed, refused, expected: the failed assertion is
          -- the one error
          rows `shouldBe` [["rates.l4", "1", "3", "1", "0", "0"]]
        _ -> pendingWith "needs bash and the skills/ directory beside jl4/"

    -- The R-X6 note must reach the machine-readable surface too: a consumer
    -- reading only "value" would be handed the silent nullity the ruling
    -- forbids (adversarial pass of 2026-09-16, G1/R1-2 — the first envelope
    -- dropped it). The key is present only on a directive that raised one.
    it "carries the run's notes in JSON, only where there are any" $ do
      env <- jsonEnvelope bin ["run", earlyActFixture, "--json"]
      case objField env "results" of
        Just (Array v) -> do
          length v `shouldBe` 2
          let notesOf r = case r of
                Object o -> KeyMap.lookup (Key.fromString "notes") o
                _        -> Nothing
          case notesOf (toList v !! 0) of
            Just (Array ns) -> do
              length ns `shouldBe` 1
              case toList ns of
                [String n] -> T.unpack n `shouldSatisfy` ("before the window opened at 3" `isInfixOf`)
                other      -> expectationFailure ("Expected one note string, got " ++ show other)
            other -> expectationFailure ("Expected a notes array on the early act, got " ++ show other)
          notesOf (toList v !! 1) `shouldBe` Nothing
        other -> expectationFailure ("Expected results array, got " ++ show other)

    it "fails on a typecheck error" $
      expectFail bin ["run", errorFixture]

    it "returns ok=false in JSON on a typecheck error" $ do
      env <- jsonEnvelope bin ["run", errorFixture, "--json"]
      objField env "ok" `shouldBe` Just (Bool False)

    -- Ruled by Meng 2026-08-01: a crashed #EVAL must be loud. Before the
    -- ruling this exited 0 with the crash buried in the output, and nothing
    -- pinned it either way.
    it "fails when a #EVAL crashes during evaluation" $
      expectFail bin ["run", evalCrashFixture]

    it "returns ok=false in JSON when a #EVAL crashes" $ do
      env <- jsonEnvelope bin ["run", evalCrashFixture, "--json"]
      objField env "ok" `shouldBe` Just (Bool False)
      case objField env "results" of
        Just (Array v) -> length v `shouldBe` 1
        other          -> expectationFailure ("Expected results array, got " ++ show other)

    -- Guards the reason as well as the outcome: the fixture must fail because
    -- it CRASHED, not because it failed to typecheck (which would make the two
    -- assertions above pass for the wrong reason). It also pins the asymmetry —
    -- the crash rule belongs to `l4 run`, which evaluates; `l4 check`, which
    -- does not, is unaffected.
    it "still typechecks the crashing fixture — l4 check succeeds on it" $
      expectOk bin ["check", evalCrashFixture] "Check succeeded."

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

    -- It did not evaluate cleanly, so it is the crash the 2026-08-01 ruling
    -- covers — unlike a clean FALSE, which stays exit 0.
    it "fails the run when an #ASSERT raises" $
      expectFail bin ["run", assertRaisesFixture]

    it "keeps kind \"assertion\", a null value and the reason in JSON when an #ASSERT raises" $ do
      env <- jsonEnvelope bin ["run", assertRaisesFixture, "--json"]
      objField env "ok" `shouldBe` Just (Bool False)
      case objField env "results" of
        Just (Array v) -> case toList v of
          [raised, waiting] -> do
            objField raised "kind"  `shouldBe` Just (String "assertion")
            objField raised "value" `shouldBe` Just Null
            case objField raised "error" of
              Just (String s) -> s `shouldSatisfy` ("assertion could not be evaluated" `T.isInfixOf`)
              other -> expectationFailure ("Expected an error string, got " ++ show other)
            -- One stuck on an input nobody supplied did not raise an error: it
            -- is undetermined, still an assertion, and says what it waits on
            -- (UNKNOWN-EVALUATION-SPEC §4.7.4, build step 3).
            objField waiting "kind"  `shouldBe` Just (String "assertion")
            objField waiting "value" `shouldBe` Just Null
            objField waiting "error" `shouldBe` Nothing
            case objField waiting "undetermined" of
              Just und -> arrayField und "needs" `shouldBe` Just [String "x"]
              other    -> expectationFailure ("Expected an undetermined field, got " ++ show other)
          other -> expectationFailure ("Expected 2 results, got " ++ show (length other))
        other -> expectationFailure ("Expected results array, got " ++ show other)

    it "still typechecks the raising fixture — l4 check succeeds on it" $
      expectOk bin ["check", assertRaisesFixture] "Check succeeded."

    -- REFUSE (R7). A refusal is neither a value, nor an evaluation error, nor
    -- an unknown fact: it is the model declining to answer, with a reason. The
    -- three tests below pin the three ways that distinction could be lost.

    -- (1) A refusal must not be treated as a crash. `l4 run` exits 0.
    it "exits 0 when a directive REFUSES — a refusal is an answer, not a crash" $
      expectOk bin ["run", refuseRunFixture] "The model refuses to answer"

    -- (2) --json gives a refusing #EVAL its own kind, and a refused #ASSERT its
    -- reason under "refused" rather than "error". A consumer that reads every
    -- non-boolean assertion out of "error" would otherwise report a designed
    -- outcome as a defect.
    it "emits kind \"refused\" for a refusing #EVAL and a refused field for a refused #ASSERT" $ do
      env <- jsonEnvelope bin ["run", refuseRunFixture, "--json"]
      objField env "ok" `shouldBe` Just (Bool True)
      case objField env "results" of
        Just (Array v) -> case toList v of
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

    -- (3) A refused BATCH row is a third terminal status, and it does NOT stop
    -- the batch: the row after it is still processed. Folding it into "error"
    -- would both mislabel it and truncate the run.
    it "gives a refusing batch row status \"refused\" and does not stop the batch" $ do
      Output code sout _ <-
        runL4 bin ["batch", refuseBatchFixture, "--inputs", refuseBatchJson]
      code `shouldBe` ExitSuccess
      nonBlankLines sout `shouldBe` 2
      sout `shouldSatisfy` ("\"status\":\"refused\"" `isInfixOf`)
      sout `shouldSatisfy` ("\"status\":\"success\"" `isInfixOf`)
      sout `shouldSatisfy` ("this schedule is not encoded for years before 2000" `isInfixOf`)

    -- A bare assumed BOOLEAN is neither TRUE nor FALSE. `#ASSERT NOT b`
    -- forces b and raises; `#ASSERT b` reduces to the symbolic b WITHOUT
    -- raising, and used to fall through to "assertion failed" — so the two
    -- polarities disagreed about the same undecidable term.
    it "reports both polarities of an #ASSERT on a bare assumed BOOLEAN as undecided" $ do
      Output _ sout _ <- runL4 bin ["run", assertAssumedFixture]
      length (filter ("assertion could not be evaluated" `isInfixOf`) (lines sout)) `shouldBe` 2
      sout `shouldSatisfy` ("assumed term" `isInfixOf`)
      sout `shouldNotSatisfy` ("assertion failed" `isInfixOf`)
      sout `shouldNotSatisfy` ("assertion satisfied" `isInfixOf`)

    it "fails the run when an #ASSERT is stuck on a bare assumed BOOLEAN" $
      expectFail bin ["run", assertAssumedFixture]

    -- The same bare term as an #EVAL's result is no value either. It used to
    -- print as one, with exit 0, while #ASSERT on it was stuck
    -- (UNKNOWN-EVALUATION-SPEC row 52).
    it "fails the run when an #EVAL's result is a bare assumed term" $
      expectFail bin ["run", evalAssumedFixture]

    it "reports a bare assumed #EVAL result as undetermined, never as a value" $ do
      env <- jsonEnvelope bin ["run", evalAssumedFixture, "--json"]
      objField env "ok" `shouldBe` Just (Bool False)
      case objField env "results" of
        Just (Array v) -> case toList v of
          [r] -> do
            -- its own kind, from build step 3 (UNKNOWN-EVALUATION-SPEC row 52)
            objField r "kind"  `shouldBe` Just (String "undetermined")
            objField r "value" `shouldBe` Just Null
            arrayField r "needs" `shouldBe` Just [String "x"]
            case objField r "message" of
              Just (String e) -> e `shouldSatisfy` ("assumed term" `T.isInfixOf`)
              other -> expectationFailure ("Expected the default report's text, got " ++ show other)
          other -> expectationFailure ("Expected 1 result, got " ++ show (length other))
        other -> expectationFailure ("Expected results array, got " ++ show other)

    -- Found in review of the step-3 rebase: reading the term an unknown
    -- stands for followed a name bound to itself (or to a cycle of names)
    -- without spending any of its budget, so these never answered. The run is
    -- killed after 20 s, which fails the test where an in-process test would
    -- hang the suite.
    describe "a name that is bound to itself, under an unknown" $
      mapM_
        (\(label, fixture, needed) ->
          it ("answers, naming the unknown it is stuck on: " ++ label) $ do
            r <- runL4Within 20 bin ["run", fixture, "--json"]
            case r of
              Nothing -> expectationFailure "l4 run did not answer within 20 s"
              Just out -> do
                out.outExit `shouldBe` ExitFailure 1
                out.outStdout `shouldSatisfy` (("\"" ++ needed ++ "\"") `isInfixOf`))
        [ ("a rule that is its own value", evalAliasLoopFixture, "f")
        , ("the same inside a list", evalAliasLoopListFixture, "x")
        , ("two names bound to each other", evalAliasCycleFixture, "f")
        ]

    -- A residual: two inputs, both named, in the order evaluation reached
    -- them, and the run fails (§4.12 row 23).
    it "names every input an undetermined #EVAL waits on, and fails the run" $ do
      env <- jsonEnvelope bin ["run", evalUndeterminedFixture, "--json"]
      objField env "ok" `shouldBe` Just (Bool False)
      case objField env "results" of
        Just (Array v) -> case toList v of
          [decided, waiting] -> do
            objField decided "kind"  `shouldBe` Just (String "value")
            objField waiting "kind"  `shouldBe` Just (String "undetermined")
            arrayField waiting "needs" `shouldBe` Just [String "x", String "y"]
          other -> expectationFailure ("Expected 2 results, got " ++ show (length other))
        other -> expectationFailure ("Expected results array, got " ++ show other)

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
            [evalBlock, traceBlock] -> k evalBlock traceBlock
            other -> expectationFailure
              ("Expected two Evaluation blocks, got " ++ show (length other)
                ++ "\n--- stdout ---\n" ++ sout)

    it "shows an #EVALTRACE directive's trace by default, and leaves a plain #EVAL's placeholder alone" $
      withBlocks ["run", runEvalTraceFixture] \evalBlock traceBlock -> do
        -- the #EVAL: unchanged, placeholder included
        evalBlock `shouldSatisfy` ("Trace:" `T.isInfixOf`)
        evalBlock `shouldSatisfy` (T.pack placeholder `T.isInfixOf`)
        -- the #EVALTRACE: the trace itself, in the layout the goldens use
        traceBlock `shouldSatisfy` ("Trace:" `T.isInfixOf`)
        traceBlock `shouldNotSatisfy` (T.pack placeholder `T.isInfixOf`)
        traceBlock `shouldSatisfy` ("┌ doubleNot OF TRUE" `T.isInfixOf`)

    -- `l4 run` given one file collects the trace of that file's own
    -- #EVALTRACEs only (traceOnlyFor, from main's #850). A trace collected for
    -- an imported module costs time and memory but changes no output, so what
    -- an example that runs the binary can see is the other half: an importing
    -- file still shows its own trace and nothing of the module it imports.
    -- Were `l4 run` to name its entry file wrongly, its own trace would be the
    -- one that went missing.
    it "shows the entry file's #EVALTRACE, and nothing of the module it imports" $ do
      Output code sout _ <- runL4 bin ["run", runEvalTraceImporterFixture]
      code `shouldBe` ExitSuccess
      T.count "Evaluation[" (T.pack sout) `shouldBe` 1
      sout `shouldSatisfy` ("┌ doubleNot OF FALSE" `isInfixOf`)
      sout `shouldNotSatisfy` ("┌ doubleNot OF TRUE" `isInfixOf`)

    -- The entry file is named to the rules by the path as given, so a path must
    -- find its own trace however it is spelled: a bare file name, run from
    -- inside the fixture directory, and an absolute path.
    it "shows the trace of a file given by a bare file name" $ do
      Output code sout _ <- runL4In (Just fixtureDir) Nothing bin ["run", "run-evaltrace.l4"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("┌ doubleNot OF TRUE" `isInfixOf`)

    it "shows the trace of a file given by an absolute path" $ do
      absFile <- makeAbsolute runEvalTraceFixture
      Output code sout _ <- runL4 bin ["run", absFile]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("┌ doubleNot OF TRUE" `isInfixOf`)

    it "`--trace full` says the same as the default" $ do
      Output _ dflt _ <- runL4 bin ["run", runEvalTraceFixture]
      Output _ full _ <- runL4 bin ["run", "--trace", "full", runEvalTraceFixture]
      full `shouldBe` dflt

    it "`--trace none` prints no Trace: section for either directive" $
      withBlocks ["run", "--trace", "none", runEvalTraceFixture] \evalBlock traceBlock -> do
        evalBlock `shouldNotSatisfy` ("Trace:" `T.isInfixOf`)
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

    it "`--trace none` leaves the trace out of stderr as well" $ do
      Output _ _ serr <- runL4 bin ["run", "--trace", "none", runEvalTraceFixture]
      serr `shouldSatisfy` ("DiagnosticSeverity_Information" `isInfixOf`)
      serr `shouldNotSatisfy` ("─────" `isInfixOf`)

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

  -- A step of a trace is printed as source, and a string literal in source is
  -- spelled with escapes: a line break as \n, a tab as \t. #595 made the printer
  -- do that so that `l4 batch` keeps a string that holds a line break; it also
  -- changed every other surface that prints a step: the Trace: block of
  -- `l4 run`, the trace `l4 trace` reports, and the `exampleCode` of the
  -- jl4-service reasoning tree (pinned in jl4-service-test). Before it, a step
  -- broke across lines inside the literal. A string VALUE, such as the one a
  -- trace ends in or the Result: block shows, is not source and keeps its
  -- line break.
  -- Ruled 2026-10-12 (bench "Main Wave Rulings", card R2, option A): the escaped
  -- form stays on every surface; recorded in specs/done/BATCH-PROCESSING-SPEC.md.
  describe "a string literal in a trace step" $ do
    let escapedStep = "IF (x GREATER THAN 0) THEN \"line\\nnext\" ELSE \"tab\\there\""

    it "is spelled as source in `l4 run`'s Trace: block, and the value keeps its line break" $ do
      Output code sout _ <- runL4 bin ["run", evalTraceLineBreakFixture]
      code `shouldBe` ExitSuccess
      let out = map (filter (/= '\r')) (lines sout)
      out `shouldSatisfy` any (escapedStep `isInfixOf`)
      -- no step ends inside a literal
      out `shouldNotSatisfy` any ("THEN \"line" `isSuffixOf`)
      -- the value does: the Result: block holds it on two lines
      out `shouldSatisfy` ([ "Result:", "  \"line", "  next\"" ] `isInfixOf`)

    it "is spelled as source in the trace `l4 trace` reports" $ do
      Output code _ serr <- runL4 bin ["trace", evalTraceLineBreakFixture]
      code `shouldBe` ExitSuccess
      let err = map (filter (/= '\r')) (lines serr)
      err `shouldSatisfy` any (escapedStep `isInfixOf`)
      err `shouldNotSatisfy` any ("THEN \"line" `isSuffixOf`)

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
      -- the third clause, which an earlier build left out altogether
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
      Output code sout _ <- runL4 bin ["run", multiClauseRenderFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("OTHERWISE `the result of clauses 2 to 3`" `isInfixOf`)
      sout `shouldNotSatisfy` mentionsOldName

  -- A value the type checker added from a TYPICALLY default is not one the
  -- author wrote, and a rendered document is read by someone who never sees
  -- the source. Inline text says so ("`rate` is 3 by default"); a field list or
  -- a table cell says it with "(by default)" after the value. A rule whose
  -- whole body is a call to another rule reads as a sentence, and a record
  -- construction as a field list, and both used to render exactly as a source
  -- that wrote the value did.
  describe "l4 render: a value the checker added from a TYPICALLY default" $ do
    let fieldsNamed name out = filter (name `isInfixOf`) (lines out)

    it "says it in the sentence for a call, and not for the value the author wrote" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", renderDefaultMarkFixture]
      code `shouldBe` ExitSuccess
      -- `the bill` leaves rate out; `the written bill` writes it. Same document,
      -- same value, two readings.
      let ls = lines sout
          saying s = any (s `isInfixOf`) ls
      saying "The bill means scaled where base is n and rate is 3 by default." `shouldBe` True
      saying "The written bill means scaled where base is n and rate is 3." `shouldBe` True
      -- the input the author did write is not marked
      saying "base is n by default" `shouldBe` False

    it "marks it in a record construction, and not the field the author wrote" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", renderDefaultMarkFixture]
      code `shouldBe` ExitSuccess
      fieldsNamed "\8212 red" sout `shouldBe`
        [ "    - colour \8212 red (by default)"
        , "    - colour \8212 red"
        ]

    it "marks a constructor, a boolean and a number of ten thousand or more" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", renderDefaultMarkFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("colour is Green by default and urgent is false by default" `isInfixOf`)
      sout `shouldSatisfy` ("fee is 12,500 by default" `isInfixOf`)

    it "still marks a call inside a larger expression, a large number too" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", renderDefaultMarkFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy`
        ("Otherwise: scaled where base is n and rate is 3 by default." `isInfixOf`)
      -- grouped to 12,500 by the exporter before the mark is looked for
      sout `shouldSatisfy`
        ("Otherwise: big fee where base is n and fee is 12,500 by default." `isInfixOf`)

    it "marks each defaulted cell of a table, and not a cell the author wrote" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", renderDefaultMarkFixture]
      code `shouldBe` ExitSuccess
      let rows = [ l | l <- lines sout, "| 1 " `isPrefixOf` dropWhile isSpace l
                                      || "| 2 " `isPrefixOf` dropWhile isSpace l ]
      case rows of
        [row1, row2] -> do
          row1 `shouldSatisfy` ("| red (by default) |" `isInfixOf`)
          row2 `shouldSatisfy` ("| blue " `isInfixOf`)
          row2 `shouldNotSatisfy` ("(by default)" `isInfixOf`)
        _ -> expectationFailure ("expected the two rows of the table, got " ++ show rows)

    it "says it in the HTML document, sentence, field list and table alike" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "html", renderDefaultMarkFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("<span class=\"var\">rate</span> is 3 by default</span>" `isInfixOf`)
      sout `shouldSatisfy` ("<span class=\"var\">rate</span> is 3</span>" `isInfixOf`)
      sout `shouldSatisfy`
        ("<tr><td class=\"field\">colour</td><td><span class=\"prose\">red (by default)</span></td></tr>" `isInfixOf`)
      sout `shouldSatisfy` ("<td><span class=\"prose\">red (by default)</span></td>" `isInfixOf`)

    it "carries it in the document JSON as the text of the value, with the shape unchanged" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "json", renderDefaultMarkFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("`rate` is 3 by default" `isInfixOf`)
      -- no key was added to a field: still exactly `label` and `value`
      sout `shouldSatisfy` ("{\"label\":\"colour\",\"value\":\"red (by default)\"}" `isInfixOf`)
      sout `shouldSatisfy` ("{\"label\":\"colour\",\"value\":\"red\"}" `isInfixOf`)

    it "says it in the Akoma Ntoso document" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "akn", renderDefaultMarkFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("rate is 3 by default" `isInfixOf`)
      sout `shouldSatisfy` ("colour \8212 red (by default)" `isInfixOf`)

  -- The limit the mark has, stated on the reference pages: it follows an
  -- argument the checker added at a call or a construction. A default taken at
  -- the root of a section GIVEN is not added to the call, so `l4 nlg` prints
  -- nothing about it, and the `presumed` list is the account. If a later change
  -- marks it, this test and those pages change together.
  describe "l4 nlg: a default taken at the root of a section GIVEN" $
    it "is not marked, while the same value written at the call is printed" $ do
      Output code sout _ <- runL4 bin ["nlg", renderDefaultMarkRootFixture]
      code `shouldBe` ExitSuccess
      map (filter (/= '\r')) (lines sout) `shouldBe`
        [ "`tax on` where `amount` is 10 is equal to 12"
        , "`tax on` where `amount` is 10 and `surcharge` is 7 is equal to 17"
        ]

  -- smucclaw/l4-ide#1115. A rule that reads a section GIVEN, defined in an
  -- IMPORTED file, reached the importer's #EVAL as a function of that GIVEN. A
  -- bare #EVAL applied it; as an operand it did not, so `PLUS 1` was an
  -- internal error, `EQUALS 30` said one side was a function, and a list or a
  -- record that held it held the function. The values are those of the same
  -- rules in one file.
  describe "l4 run: an imported rule that reads a section GIVEN, used as an operand" $ do
    it "gives its value in every position, and keeps a rule with inputs and a constructor functions" $ do
      o <- runL4 bin ["run", sectionGivenImportOperandCall]
      let Output code sout _ = o
          resultOf n = T.strip (T.takeWhile (/= '\n') (T.drop (T.length "Result:\n") (snd (T.breakOn "Result:\n" (resultIn n o)))))
      code `shouldBe` ExitSuccess
      sout `shouldNotSatisfy` ("Internal error" `isInfixOf`)
      map resultOf [1 .. 30] `shouldBe`
        [ "30", "31", "31", "31", "31", "29", "60", "15"
        , "TRUE", "FALSE", "TRUE", "TRUE", "assertion satisfied", "assertion satisfied"
        , "TRUE", "FALSE", "1"
        , "LIST 30, 1", "Pair OF 30, 2", "31", "31"
        , "3", "4", "\"thirty\""
        , "6", "7", "6", "Pair OF 1, 2", "7", "8"
        ]

    -- Three files: the middle one uses the rule as an operand and has a
    -- section GIVEN of its own, and this one imports the middle one.
    it "gives its value through a middle file that uses it as an operand and has a section GIVEN of its own" $ do
      o <- runL4 bin ["run", sectionGivenImportOperandChain]
      let Output code sout _ = o
          resultOf n = T.strip (T.takeWhile (/= '\n') (T.drop (T.length "Result:\n") (snd (T.breakOn "Result:\n" (resultIn n o)))))
      code `shouldBe` ExitSuccess
      sout `shouldNotSatisfy` ("Internal error" `isInfixOf`)
      map resultOf [1 .. 5] `shouldBe` ["31", "34", "35", "32", "TRUE"]

    it "says it is stuck on the assumed term, never that L4 has a bug, where the section GIVEN has no default" $ do
      Output code sout serr <- runL4 bin ["run", sectionGivenImportOperandUnset]
      code `shouldBe` ExitFailure 1
      (sout <> serr) `shouldNotSatisfy` ("Internal error" `isInfixOf`)
      let out = filter (/= '\r') sout
      forM_ [1 .. 7] \n -> do
        evalBlockIn n out `shouldSatisfy` T.isInfixOf "needed to know the value of"
        evalBlockIn n out `shouldSatisfy` T.isInfixOf "an assumed term"

  -- smucclaw/l4-ide#1118. The same defect for a CONTRACT. A rule that reads a
  -- section GIVEN and returns a contract, defined in an IMPORTED file, stopped
  -- with "given signatures' values' lengths do not match" when an importer
  -- wrote it as an operand of RAND or ROR, or under an IF that was the
  -- operand: the compound applies its operand to the time and the events, and
  -- those reached the closure in place of the section GIVEN. Each answer is
  -- compared with the answer to the same rules joined into one file, and some
  -- are named, so that two runs that stopped alike would not pass.
  describe "l4 run: an imported contract that reads a section GIVEN, used as an operand of RAND or ROR" $ do
    it "gives, in every position, the answer the same rules give in one file" $ do
      imported <- runL4 bin ["run", sectionGivenImportContractCall]
      single <- runJoinedFiles bin [sectionGivenImportContractDef, sectionGivenImportContractCall]
      let Output code sout serr = imported
          resultAt n = resultBodyIn n imported
      code `shouldBe` ExitSuccess
      (sout <> serr) `shouldNotSatisfy` ("Internal error" `isInfixOf`)
      evaluationCount imported `shouldBe` 39
      evaluationCount single `shouldBe` 39
      forM_ [1 .. 39] \n -> resultBodyIn n imported `shouldBe` resultBodyIn n single
      -- `left reader`: Alice pays at 4, inside her 5, and then at 7, after it
      resultAt 1 `shouldNotSatisfy` T.isInfixOf "BY Alice"
      resultAt 2 `shouldSatisfy` T.isInfixOf "BY Alice BECAUSE \"late\""
      -- `or, left reader`: in time she satisfies the alternative
      T.strip (T.drop (T.length "Result:") (resultAt 5)) `shouldBe` "FULFILLED"
      -- `both readers`: the same contract twice, so Alice breaches twice
      T.count "BY Alice BECAUSE \"late\"" (resultAt 10) `shouldBe` 2
      -- `under an IF, else`, late
      resultAt 20 `shouldSatisfy` T.isInfixOf "BY Alice BECAUSE \"late\""

    it "gives its answer through a middle file that has a section GIVEN of its own and uses it as an operand or a HENCE" $ do
      mid <- runL4 bin ["run", sectionGivenImportContractMid]
      chain <- runL4 bin ["run", sectionGivenImportContractChain]
      single <- runJoinedFiles bin
        [sectionGivenImportContractDef, sectionGivenImportContractMid, sectionGivenImportContractChain]
      forM_ [mid, chain] \o -> do
        o.outExit `shouldBe` ExitSuccess
        o.outStdout `shouldNotSatisfy` ("Internal error" `isInfixOf`)
      evaluationCount mid `shouldBe` 3
      evaluationCount chain `shouldBe` 4
      evaluationCount single `shouldBe` 7
      forM_ [1 .. 3] \n -> resultBodyIn n mid `shouldBe` resultBodyIn n single
      forM_ [1 .. 4] \n -> resultBodyIn n chain `shouldBe` resultBodyIn (n + 3) single
      forM_ [chain, mid] \o -> resultBodyIn 1 o `shouldSatisfy` T.isInfixOf "BY Alice BECAUSE \"late\""

    it "says it is stuck on the assumed term, never that L4 has a bug, where the section GIVEN has no default" $ do
      imported@(Output code sout serr) <- runL4 bin ["run", sectionGivenImportContractUnset]
      single <- runJoinedFiles bin [sectionGivenImportContractDef, sectionGivenImportContractUnset]
      code `shouldBe` ExitFailure 1
      (sout <> serr) `shouldNotSatisfy` ("Internal error" `isInfixOf`)
      evaluationCount imported `shouldBe` 3
      forM_ [1 .. 3] \n -> do
        resultBodyIn n imported `shouldSatisfy` T.isInfixOf "needed to know the value of"
        resultBodyIn n imported `shouldSatisfy` T.isInfixOf "an assumed term"
        resultBodyIn n imported `shouldBe` resultBodyIn n single

  -- `Marker WITHAL` on a record with no fields checks to a named application
  -- with nothing written. It used to render as a field list with no fields
  -- ("The marker is a Marker with:" and nothing after it) and as "Marker where"
  -- (found by the Opus review of the combined branch, 2026-10-12).
  describe "l4 render and l4 nlg: T WITHAL on a record with no fields" $ do
    it "reads as the record's name where it stands, with no text left hanging" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", renderEmptyRecordFixture]
      code `shouldBe` ExitSuccess
      let ls = map (filter (/= '\r')) (lines sout)
      -- a rule whose whole body is the record, an argument, and a field's value
      ls `shouldSatisfy` any ("The marker means Marker." `isInfixOf`)
      ls `shouldSatisfy` any ("Check if is marker for Marker." `isInfixOf`)
      ls `shouldSatisfy` ("    - mark \8212 Marker" `elem`)
      -- the field that has a value still shows it
      ls `shouldSatisfy` ("    - n \8212 1" `elem`)
      sout `shouldNotSatisfy` ("where" `isInfixOf`)
      sout `shouldNotSatisfy` ("is a Marker with" `isInfixOf`)

    it "says the record's name in the HTML document too" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "html", renderEmptyRecordFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("The marker</span> means" `isInfixOf`)
      sout `shouldNotSatisfy` ("Marker where" `isInfixOf`)
      sout `shouldNotSatisfy` ("is a Marker with" `isInfixOf`)

    it "prints the name, and no \"where\", in the natural-language line" $ do
      Output code sout _ <- runL4 bin ["nlg", renderEmptyRecordFixture]
      code `shouldBe` ExitSuccess
      map (filter (/= '\r')) (lines sout) `shouldBe` [ "`is marker` with `Marker`" ]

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

    -- smucclaw/l4-ide#1082: the parser publishes the warning, then the checker
    -- publishes again with its own Information note added. The pipeline logs
    -- each publish whole, and the CLI printed both, so the parser's warning was
    -- printed once per stage. Only the last list of the file is printed now.
    it "prints a parser warning once when the checker adds a diagnostic of its own" $ do
      let fixture = fixtureDir </> "warning-printed-once.l4"
          warning = "Two or more @nonassertable marks sit above one construct"
          occurrences needle hay = length (filter (needle `isPrefixOf`) (tails hay))
      Output code sout serr <- runL4 bin ["check", fixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("Check succeeded." `isInfixOf`)
      occurrences warning serr `shouldBe` 1
      -- Positive control: the checker's note on `#CHECK x` is still printed,
      -- so the warning is single because the last list, which holds both, is
      -- the one printed, not because the second publish was dropped.
      let err = filter (/= '\r') serr
      err `shouldSatisfy` isInfixOf "Range:    6:1-6:9"
      length (filter (isInfixOf "Severity: DiagnosticSeverity_Information") (lines err)) `shouldBe` 1
      -- `--json` carries one string per printed block; the warning is in one.
      env <- jsonEnvelope bin ["check", fixture, "--json"]
      case objField env "diagnostics" of
        Just (Array v) ->
          sum [occurrences warning (T.unpack t) | String t <- toList v] `shouldBe` 1
        other -> expectationFailure ("Expected diagnostics array, got " ++ show other)

    -- The same across an IMPORT: each file's last list once, where it fell in
    -- the log, so the imported file's first.
    it "prints each file's parser warning once when an imported file has one too" $
      withSystemTempDirectory "l4-warning-printed-once" \dir -> do
        let marks = "@nonassertable\n@nonassertable\nGIVETH A NUMBER\n"
            occurrences needle hay = length (filter (needle `isPrefixOf`) (tails hay))
        writeFile (dir </> "warnonce.l4") (marks <> "y MEANS 2\n\n#CHECK y\n")
        writeFile (dir </> "main.l4") ("IMPORT warnonce\n\n" <> marks <> "x MEANS y\n\n#CHECK x\n")
        Output code _ serr <- runL4 bin ["check", dir </> "main.l4"]
        code `shouldBe` ExitSuccess
        let err = filter (/= '\r') serr
            files = [ f | l <- lines err, Just f <- [stripPrefix "File:" l] ]
        occurrences "Two or more @nonassertable marks" err `shouldBe` 2
        occurrences "Info | updateFileDiagnostics published different" err `shouldBe` 2
        map (unwords . words) files `shouldBe` ["warnonce.l4", "warnonce.l4", "main.l4", "main.l4"]

    it "warns that a multi-clause DECIDE misses a case, and still succeeds" $ do
      let fixture = fixtureDir </> "multi-clause-missing.l4"
      Output code sout serr <- runL4 bin ["check", fixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("Check succeeded." `isInfixOf`)
      serr `shouldSatisfy` ("does not cover all cases" `isInfixOf`)
      serr `shouldSatisfy` ("DECIDE `price` Blue IS" `isInfixOf`)

    -- An annotation this version of L4 does not know is a warning, not a lexer
    -- error: the file still checks and runs, and the one diagnostic names it.
    it "succeeds on a file with an unknown annotation, and warns once" $ do
      expectOk bin ["check", unknownAnnotationFixture] "Check succeeded."
      env <- jsonEnvelope bin ["check", unknownAnnotationFixture, "--json"]
      objField env "ok" `shouldBe` Just (Bool True)
      case objField env "diagnostics" of
        Just (Array v) -> do
          let diags = [t | String t <- toList v]
          length diags `shouldBe` 1
          diags `shouldSatisfy` all ("DiagnosticSeverity_Warning" `T.isInfixOf`)
          diags `shouldSatisfy` all ("@future-annotation" `T.isInfixOf`)
        other -> expectationFailure ("Expected diagnostics array, got " ++ show other)

    it "succeeds on a file whose @lang has no language, and warns once" $ do
      expectOk bin ["check", malformedLangFixture] "Check succeeded."
      env <- jsonEnvelope bin ["check", malformedLangFixture, "--json"]
      objField env "ok" `shouldBe` Just (Bool True)
      case objField env "diagnostics" of
        Just (Array v) -> do
          let diags = [t | String t <- toList v]
          length diags `shouldBe` 1
          diags `shouldSatisfy` all ("DiagnosticSeverity_Warning" `T.isInfixOf`)
          diags `shouldSatisfy` all ("Malformed annotation `@lang`" `T.isInfixOf`)
        other -> expectationFailure ("Expected diagnostics array, got " ++ show other)

  -- A field of an action written as a placeholder in a rule, with the spelling
  -- of a function of `prelude`. The golden suite does not hold these: a golden of
  -- a file that imports a library records the checker's log of where the library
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
      occurrences "Code:     check/action-pattern-not-comparable" err `shouldBe` 7
      occurrences "Code:" err `shouldBe` 7
      err `shouldSatisfy` isInfixOf "sum (defined at prelude.l4:"
      err `shouldSatisfy` isInfixOf "FUNCTION FROM LIST OF NUMBER TO NUMBER"
      err `shouldSatisfy` isInfixOf "count (defined at prelude.l4:"
      err `shouldSatisfy` isInfixOf "names each of these functions"
      -- Both functions called max, each with its type: two lines, in the one error.
      occurrences "max (defined at prelude.l4:" err `shouldBe` 4
      err `shouldSatisfy` isInfixOf
        "FUNCTION FROM MAYBE OF NUMBER AND MAYBE OF NUMBER TO MAYBE OF NUMBER"
      err `shouldSatisfy` isInfixOf "FUNCTION FROM NUMBER AND NUMBER TO NUMBER"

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

    -- The hint reads `@lang` tokens and the ignored-annotation warning reads
    -- the lexer's trivia, so neither can take the other's line: a module with
    -- both gets both, once each, and the exit code is the check's.
    it "gives the hint and the ignored-annotation warning once each, in one module" $ do
      Output code _ serr <- runL4 bin ["check", langEnAndUnknownFixture]
      code `shouldBe` ExitSuccess
      length (T.breakOnAll (T.pack hintText) (T.pack serr)) `shouldBe` 1
      length (T.breakOnAll "Unknown annotation `@future-annotation`" (T.pack serr)) `shouldBe` 1
      -- the hint is a hint and the warning a warning, and nothing is an error
      serr `shouldSatisfy` ("DiagnosticSeverity_Hint" `isInfixOf`)
      serr `shouldSatisfy` ("DiagnosticSeverity_Warning" `isInfixOf`)
      serr `shouldNotSatisfy` ("DiagnosticSeverity_Error" `isInfixOf`)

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
    -- @#ASSERT P@ and @#ASSERT NOT P@ for a @P@ that raises, then one clean
    -- TRUE and one clean FALSE as controls.
    let assertRaisesPairFixture = fixtureDir </> "assert-raises-pair.l4"
        -- Every @#ASSERT@ decides: one holds, one does not.
        assertCleanFixture = fixtureDir </> "assert-clean.l4"

    -- Alone, so that it cannot be the `NOT b` (which raises either way) that
    -- fails the run. (Main's test of this name collided with unstable's, which
    -- reads the two-#ASSERT fixture; renamed when carried.)
    it "fails the run on a lone #ASSERT stuck on a bare assumed BOOLEAN" $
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

    -- The other side of the line: a clean FALSE is a verdict, not a crash.
    -- Not run on unstable (D4, CONFLICT-DECISIONS.md): main exits 0 on a clean FALSE
    -- #ASSERT; unstable exits 1 on it, as ruled by Meng 2026-09-29
    -- ('L4.Cli.Run.evalDirectiveFailsRun').
    xit "leaves a clean FALSE #ASSERT at exit 0, reported as failed" $ do
      Output code sout _ <- runL4 bin ["run", assertCleanFixture]
      code `shouldBe` ExitSuccess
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
  -- doc/tutorials/getting-started/l4-cli.md and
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
      evalBlockIn 1 out `shouldSatisfy` T.isInfixOf "Result:\n  2\n"
      evalBlockIn 2 out `shouldSatisfy` T.isInfixOf "Result:\n  4\n"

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
  -- failure of the run, so the run exits 0 (a failed #ASSERT exits 1 on unstable);
  -- an #ASSERT that RAISES still exits 1, and the two must not be conflated.
  describe "l4 run on a directive that refuses" $ do
    let refuseEvalFixture = fixtureDir </> "refuse-eval.l4"
        refuseAssertFixture = fixtureDir </> "refuse-assert.l4"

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

    -- A failed #ASSERT REFUSED is a verdict, as a clean FALSE #ASSERT is.
    -- Not run on unstable (D4): a failed #ASSERT REFUSED exits 1 there, as a clean
    -- FALSE #ASSERT does ('L4.Cli.Run.evalDirectiveFailsRun').
    xit "leaves a failed #ASSERT REFUSED at exit 0, with what failed and why" $ do
      Output code sout _ <- runL4 bin ["run", fixtureDir </> "assert-refused-fails.l4"]
      code `shouldBe` ExitSuccess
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

  -- The REPL reads a file again from disk at :reload, :load and :reset: the
  -- file it has loaded, every module that file imports, directly or not, and
  -- a module added with :import (smucclaw/l4-ide#1099). Each session stays
  -- open across the changes, which are made between two of its lines, and the
  -- tests check the answers it gives after them. Where a test also starts a
  -- fresh REPL on the files as they are at the end, it checks that the two
  -- agree.
  describe "the REPL after a file changes on disk" $ do
    mRepl <- runIO locateReplBinary
    let withRepl act = maybe (pendingWith "jl4-repl was not found: set L4_REPL_BIN, or build it with `cabal build jl4-repl`") act mRepl
        inDir work name text = OnDisk (writeFile (work </> name) text)
        -- the replies to the lines, numbered from 0, that ask for an answer
        answers ixs rs = [ r | (i, r) <- zip [0 :: Int ..] rs, i `elem` ixs ]
        -- A fresh REPL on main.l4, started in its folder, as the session is
        fresh repl work queries = replRepliesFor work repl (work </> "main.l4") queries

    it "reads the loaded file again at :reload, at :load and at :reset" $ withRepl \repl ->
      withSystemTempDirectory "l4-repl-edit" \work -> do
        writeFile (work </> "main.l4") "x MEANS 1\n"
        rs <- replSession repl work ["main.l4"]
          [ Send "x"
          , inDir work "main.l4" "x MEANS 2\n", Send ":reload", Send "x"
          , inDir work "main.l4" "x MEANS 3\n", Send ":load main.l4", Send "x"
          , inDir work "main.l4" "x MEANS 4\n", Send ":reset", Send "x"
          ]
        answers [0, 2, 4, 6] rs `shouldBe` ["1", "2", "3", "4"]
        map (T.takeWhile (/= ':')) (answers [1, 3, 5] rs) `shouldBe` ["Reloaded", "Loaded", "REPL reset. Reloaded"]
        fresh repl work ["x"] `shouldReturn` ["4"]

    -- The REPL runs on, so the listing of a folder that was read at the load is
    -- kept (`FolderListing`) while the folder is unchanged. It is kept only if
    -- the folder had been still for two seconds when it was read, so the
    -- example makes the folder still before the REPL starts: the harness
    -- creates `repl-stderr.log` in the folder, which changes it, so the example
    -- creates that file first, and then leaves the folder alone for three
    -- seconds. The folder is read when main.l4 loads (`IMPORT helper`, a file
    -- the folder holds); `zzmod.l4` is there, not imported. Renamed to
    -- `Zzmod.l4` between two lines, then imported, it must be refused. A listing
    -- kept from the load still has `zzmod.l4`, and on a case-insensitive disk
    -- (macOS, Windows) the disk says yes to `zzmod.l4`, so a listing that was
    -- not read again would agree with the disk and the import would load
    -- `Zzmod.l4` as `zzmod`. The rename changes the folder's times, so the next
    -- resolution reads it again. On a case-sensitive disk (Linux) the disk says
    -- no to `zzmod.l4`, and the answer is a refusal whatever the listing says:
    -- there it cannot fail for a stale listing. It guards only
    -- where listings are kept: on Windows nothing is kept, and it is pending.
    it "refuses a file renamed to other capitals after the folder was listed at the load" $ withRepl \repl ->
      if Info.os == "mingw32" then pendingWith "nothing is kept on Windows" else
      withSystemTempDirectory "l4-repl-edit" \work -> do
        writeFile (work </> "helper.l4") "`the helper` MEANS 1\n"
        writeFile (work </> "main.l4") "IMPORT helper\n\nx MEANS `the helper`\n"
        writeFile (work </> "zzmod.l4") "`the zz` MEANS 5\n"
        writeFile (work </> "repl-stderr.log") ""
        threadDelay 3000000
        rs <- replSession repl work ["main.l4"]
          [ Send "1 PLUS 1"
          , OnDisk (renameFile (work </> "zzmod.l4") (work </> "Zzmod.l4"))
          , Send ":import zzmod"
          , Send "`the zz`"
          ]
        case rs of
          [firstLine, _, nextLine] -> do
            T.strip firstLine `shouldBe` "2"
            T.strip nextLine `shouldNotBe` "5"
            nextLine `shouldSatisfy` T.isInfixOf "Failed to type check expression"
          other -> expectationFailure ("Expected 3 replies, got " ++ show other)

    it "sees a definition added to the loaded file, at :reload" $ withRepl \repl ->
      withSystemTempDirectory "l4-repl-edit" \work -> do
        writeFile (work </> "main.l4") "x MEANS 1\n"
        rs <- replSession repl work ["main.l4"]
          [ Send "x"
          , inDir work "main.l4" "x MEANS 1\n\nfoo MEANS 5\n", Send ":reload", Send "foo", Send "x"
          ]
        answers [0, 2, 3] rs `shouldBe` ["1", "5", "1"]

    -- `the other` is imported and never changed: the control, which checks
    -- that it still gives its answer.
    it "reads again a module the loaded file imports, directly or not, and still answers from one nobody changed" $ withRepl \repl ->
      withSystemTempDirectory "l4-repl-edit" \work -> do
        writeFile (work </> "leaf.l4") "`the leaf` MEANS 10\n"
        writeFile (work </> "mid.l4") "IMPORT leaf\n\n`the mid` MEANS `the leaf` PLUS 1\n"
        writeFile (work </> "other.l4") "`the other` MEANS 7\n"
        writeFile (work </> "main.l4") "IMPORT mid\nIMPORT other\n\nx MEANS `the mid`\n"
        rs <- replSession repl work ["main.l4"]
          [ Send "x"
          , inDir work "leaf.l4" "`the leaf` MEANS 20\n", Send ":reload", Send "x"
          , inDir work "mid.l4" "IMPORT leaf\n\n`the mid` MEANS `the leaf` PLUS 2\n", Send ":load main.l4", Send "x"
          , inDir work "leaf.l4" "`the leaf` MEANS 30\n", Send ":reset", Send "x"
          , Send "`the other`"
          ]
        answers [0, 2, 4, 6, 7] rs `shouldBe` ["11", "21", "22", "32", "7"]
        fresh repl work ["x", "`the other`"] `shouldReturn` ["32", "7"]

    -- What the REPL says while the import is broken is #1025's to decide, so
    -- only the answer once it is fixed is pinned here. Loading the fixed
    -- module itself is case (b) of the issue.
    it "takes a fix to a module the loaded file imports, and loads the fixed module" $ withRepl \repl ->
      withSystemTempDirectory "l4-repl-edit" \work -> do
        writeFile (work </> "lib.l4") "`the answer` MEANS `no such name`\n"
        writeFile (work </> "main.l4") "IMPORT lib\n\nx MEANS 1\n"
        rs <- replSession repl work ["main.l4"]
          [ Send "`the answer`"
          , inDir work "lib.l4" "`the answer` MEANS 42\n", Send ":reload", Send "`the answer`"
          , Send ":load lib.l4", Send "`the answer`"
          ]
        case rs of
          [broken, reloaded, fixed, loadedLib, inLib] -> do
            broken `shouldNotBe` "42"
            T.takeWhile (/= ':') reloaded `shouldBe` "Reloaded"
            fixed `shouldBe` "42"
            T.takeWhile (/= ':') loadedLib `shouldBe` "Loaded"
            inLib `shouldBe` "42"
          other -> expectationFailure ("Expected 5 replies, got " ++ show other)

    it "says the loaded file has errors once it has, and answers once they are fixed" $ withRepl \repl ->
      withSystemTempDirectory "l4-repl-edit" \work -> do
        writeFile (work </> "main.l4") "x MEANS 1\n"
        rs <- replSession repl work ["main.l4"]
          [ Send "x"
          , inDir work "main.l4" "x MEANS 1 PLUS\n", Send ":reload"
          , inDir work "main.l4" "x MEANS 2\n", Send ":reload", Send "x"
          ]
        case rs of
          [first, broken, fixed, answer] -> do
            first `shouldBe` "1"
            T.takeWhile (/= ':') broken `shouldBe` "Error reloading"
            T.takeWhile (/= ':') fixed `shouldBe` "Reloaded"
            answer `shouldBe` "2"
          other -> expectationFailure ("Expected 4 replies, got " ++ show other)

    it "takes a fix to a loaded file that had errors when it was first loaded" $ withRepl \repl ->
      withSystemTempDirectory "l4-repl-edit" \work -> do
        writeFile (work </> "main.l4") "x MEANS 1 PLUS\n"
        rs <- replSession repl work ["main.l4"]
          [ inDir work "main.l4" "x MEANS 2\n", Send ":reload", Send "x" ]
        map (T.takeWhile (/= ':')) (take 1 rs) `shouldBe` ["Reloaded"]
        drop 1 rs `shouldBe` ["2"]

    it "reads again a module added with :import" $ withRepl \repl ->
      withSystemTempDirectory "l4-repl-edit" \work -> do
        writeFile (work </> "lib.l4") "`the answer` MEANS 42\n"
        writeFile (work </> "main.l4") "x MEANS 1\n"
        rs <- replSession repl work ["main.l4"]
          [ Send ":import lib", Send "`the answer`"
          , inDir work "lib.l4" "`the answer` MEANS 43\n", Send ":reload", Send "`the answer`"
          ]
        answers [1, 3] rs `shouldBe` ["42", "43"]

    -- A module deleted from disk is not answered from what the REPL read of it
    -- before: the reply is the one a fresh REPL gives without it.
    it "stops answering from a module that has been deleted" $ withRepl \repl ->
      withSystemTempDirectory "l4-repl-edit" \work -> do
        writeFile (work </> "lib.l4") "`the answer` MEANS 42\n"
        writeFile (work </> "main.l4") "IMPORT lib\n\nx MEANS 1\n"
        rs <- replSession repl work ["main.l4"]
          [ Send "`the answer`"
          , OnDisk (removeFile (work </> "lib.l4")), Send ":reload", Send "`the answer`"
          ]
        freshReply <- fresh repl work ["`the answer`"]
        answers [0] rs `shouldBe` ["42"]
        answers [2] rs `shouldBe` freshReply
        freshReply `shouldNotBe` ["42"]

    -- A file that is not there does not end the session: :load says so and
    -- keeps the file loaded before, and a line after the loaded file was
    -- deleted is still answered (decided by Claude 2026-11-25, pending Meng's
    -- review). 'replSession' fails the test if the REPL ends.
    it "keeps the file it had loaded when :load names a file that is not there" $ withRepl \repl ->
      withSystemTempDirectory "l4-repl-edit" \work -> do
        writeFile (work </> "main.l4") "x MEANS 1\n"
        rs <- replSession repl work ["main.l4"] [Send ":load nosuch.l4", Send "x", Send ":l nosuch.l4", Send "x"]
        map (saysNoFile "Error: " "nosuch.l4") (answers [0, 2] rs) `shouldBe` [True, True]
        answers [1, 3] rs `shouldBe` ["1", "1"]

    -- The same words for a loaded file that has gone, at :reload and :reset,
    -- and at start-up for one that was never there.
    it "goes on answering after the loaded file is deleted" $ withRepl \repl ->
      withSystemTempDirectory "l4-repl-edit" \work -> do
        writeFile (work </> "main.l4") "x MEANS 1\n"
        rs <- replSession repl work ["main.l4"]
          [ Send "x", OnDisk (removeFile (work </> "main.l4")), Send ":reload", Send "x", Send ":reset", Send "1 PLUS 1" ]
        case rs of
          [before', reloaded, _x, reset, sum'] -> do
            before' `shouldBe` "1"
            reloaded `shouldSatisfy` saysNoFile "Error reloading: " "main.l4"
            reset `shouldSatisfy` saysNoFile "Error reloading: " "main.l4"
            sum' `shouldBe` "2"
          other -> expectationFailure ("Expected 5 replies, got " ++ show other)

    it "says so when it is started on a file that is not there, and goes on answering" $ withRepl \repl ->
      withSystemTempDirectory "l4-repl-edit" \work -> do
        (banner, rs) <- replSessionWithBanner repl work ["nosuch.l4"] [Send "1 PLUS 1"]
        filter ("Error" `T.isPrefixOf`) (T.lines banner) `shouldSatisfy` \case
          [line] -> saysNoFile "Error loading file: " "nosuch.l4" line
          _ -> False
        rs `shouldBe` ["2"]

    -- On a disk that ignores capitals, lib.l4 renamed to Lib.l4 can still be
    -- read as lib.l4, but `IMPORT lib` does not find it (smucclaw/l4-ide#1080).
    -- On a disk that does not ignore them it cannot be read, and the test
    -- checks the same answers. `the other` is imported under its own capitals
    -- and never changed: the control, which checks that it still gives its
    -- answer.
    it "stops answering from a module renamed to other capitals, as a fresh REPL does" $ withRepl \repl ->
      withSystemTempDirectory "l4-repl-edit" \work -> do
        writeFile (work </> "lib.l4") "`the answer` MEANS 42\n"
        writeFile (work </> "other.l4") "`the other` MEANS 7\n"
        writeFile (work </> "main.l4") "IMPORT lib\nIMPORT other\n\nx MEANS 1\n"
        rs <- replSession repl work ["main.l4"]
          [ Send "`the answer`"
          , OnDisk (renameFile (work </> "lib.l4") (work </> "Lib.l4")), Send ":reload", Send "`the answer`", Send "`the other`"
          ]
        freshReplies <- fresh repl work ["`the answer`", "`the other`"]
        answers [0] rs `shouldBe` ["42"]
        answers [2, 3] rs `shouldBe` freshReplies
        freshReplies `shouldBe` ["Failed to type check expression", "7"]

    -- A line reads no file again: it answers from the files as the last
    -- :load, :reload or :reset read them (decided by Claude 2026-11-25,
    -- pending Meng's review), and :reload then sees both changes.
    it "answers a line from the files as they were read, until :reload" $ withRepl \repl ->
      withSystemTempDirectory "l4-repl-edit" \work -> do
        writeFile (work </> "lib.l4") "`the answer` MEANS 42\n"
        writeFile (work </> "main.l4") "IMPORT lib\n\nx MEANS 1\n"
        rs <- replSession repl work ["main.l4"]
          [ Send "x", Send "`the answer`"
          , inDir work "main.l4" "IMPORT lib\n\nx MEANS 2\n", inDir work "lib.l4" "`the answer` MEANS 43\n"
          , Send "x", Send "`the answer`", Send ":reload", Send "x", Send "`the answer`"
          ]
        answers [0, 1, 2, 3, 5, 6] rs `shouldBe` ["1", "42", "1", "42", "2", "43"]

  -- A rule that may refuse to answer gets no query plan, from the REPL or from
  -- the language server: each says why in the one sentence core gives, which
  -- names the rule and every reason it may refuse with, read from the rule and
  -- from the definitions it calls, in a file it imports or in its own. A rule
  -- beside it is planned. The REPL declines a rule over a number that may
  -- refuse, where the ladder would draw nothing. The language server answers
  -- l4/queryPlan for the rule whose decision graph it drew last, and decides
  -- the decline when it draws the graph.
  -- QUESTIONS, option A, accepted by Meng 2026-12-26: no question list for a
  -- rule that may refuse, and the planner says why.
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

  -- The warnings main added beside the redundant-`@lang en` hint (558e019a8,
  -- 7cafe2435, bb907feab); the hint's own cases are in "l4 check: a redundant
  -- @lang en" above. Each is a warning, and the check still succeeds.
  describe "l4 check: two @lang lines, a percent pair, a lone tag (carried from main)" $ do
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
          checkCode <- withSystemTempDirectory "l4-cli-test-format" \tmp -> do
            let formatted = tmp </> takeFileName fixture
            writeFile formatted sout
            Output c _ _ <- runL4 bin ["check", formatted]
            pure c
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
          soutBytes <- BS.hGetContents hout
          _ <- BS.hGetContents herr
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

  ----------------------------------------------------------------------------
  -- @desc attachment (L4.Parser.ResolveAnnotation)
  --
  -- `instance HasDesc (Expr n)` was `pure`, so a @desc written above a WHERE
  -- binding reached no node at all; its first repair descended only into a
  -- WHERE/LET at the top of a body, so one nested inside another expression
  -- still vanished. In EVERY failing case `l4 check` reported success and the
  -- annotation was simply gone, which is why these are asserted rather than
  -- assumed. Neither property is visible in a jl4-test corpus golden — none of
  -- evaluation, exactprint, nlg or schema shows which node owns a desc — so
  -- the oracles here are the two surfaces that do show it.
  ----------------------------------------------------------------------------
  describe "@desc attachment to WHERE/LET bindings" $ do
    it "gives a WHERE binding's @desc to that binding, not to a later top-level decl" $ do
      -- The glossary is the ownership oracle: `auto terms:` keys every entry by
      -- the name of the definition that owns the gloss. `descPrecedesNode`
      -- admits any preceding desc within 8 columns of slack, so "the NEXT
      -- top-level declaration claims it" is the behaviour this replaced, not a
      -- hypothetical — and the fixture's next declaration deliberately carries
      -- no @desc of its own, so a mis-attachment would show up as its key.
      Output code sout serr <- runL4 bin ["export", "docassemble", descAttachmentFixture]
      unless (code == ExitSuccess) $
        expectationFailure ("emit failed\n--- stderr ---\n" ++ serr)
      case [ b | b <- yamlBlocks sout, "auto terms:" `isInfixOf` b ] of
        [glossary] -> do
          shouldContain'    "the glossary" glossary
            "\"title is clean\": \"BINDINGGLOSS the title is free of encumbrance\""
          shouldNotContain' "the glossary" glossary "claim window in days"
        other -> expectationFailure $
          "expected exactly one `auto terms:` block, found " ++ show (length other)

    it "gives a LET binding nested inside another expression its own @desc" $ do
      -- `l4 ast` is the oracle here, because the glossary cannot see this one:
      -- `collectGlossary` walks only a WHERE/LET at the TOP of a decide body.
      -- The AST prints an annotation's desc payload once per node that owns it
      -- and once per raw `TDesc` token, so "owned" is exactly "occurs somewhere
      -- other than inside a TDesc". Unattached, that count is 0 — which is the
      -- state this fixture was written against.
      Output code sout _ <- runL4 bin ["ast", descAttachmentFixture]
      code `shouldBe` ExitSuccess
      for_ ["NESTEDGLOSS", "BINDINGGLOSS"] \gloss -> do
        let owned = countInfix gloss sout - countInfix ("TDesc \" " ++ gloss) sout
        unless (owned >= 1) $
          expectationFailure $
            show gloss ++ " reaches no node's `desc`: it occurs "
            ++ show (countInfix gloss sout) ++ " times in the AST, all of them as a "
            ++ "raw TDesc token, so the annotation was dropped silently"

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

    -- W8: a default that took effect is a node of the graph, as it is a line
    -- of the text trace, and an IF still labels its condition by position.
    it "draws a default that took effect, and an IF keeps its labelled condition" $ do
      Output code sout _ <- runL4 bin ["trace", traceDefaultFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("the rate took its default (declared at trace-default.l4:" `isInfixOf`)
      sout `shouldSatisfy` ("has capacity took its default (declared at trace-default.l4:" `isInfixOf`)
      -- one edge is the IF's, and it is the one into the condition, not into
      -- the default that hangs below the condition
      countInfix "label=IF" sout `shouldBe` 1

    -- Review N2 of W8: a trace cut off at its display limit before the step that
    -- read the default shows the default all the same, once, inside the trace (and
    -- not as a line of the note outside it), and in the graph.
    it "shows a default that a truncated trace did not reach" $ do
      Output code sout serr <- runL4 bin ["trace", traceDefaultTruncatedFixture]
      code `shouldBe` ExitSuccess
      let said = "the rate took its default (declared at trace-default-truncated.l4:"
          (beforeTrace, fromTrace) = breakOn "─────" serr
      serr `shouldSatisfy` ("trace truncated" `isInfixOf`)
      countInfix said serr `shouldBe` 1
      said `shouldSatisfy` (`isInfixOf` fromTrace)
      said `shouldSatisfy` (`notInfixOf` beforeTrace)
      countInfix said sout `shouldBe` 1

  describe "l4 state-graph" $ do
    it "fails on a file without regulative rules" $ do
      Output code _ serr <- runL4 bin ["state-graph", cleanFixture]
      code `shouldSatisfy` (/= ExitSuccess)
      serr `shouldSatisfy` ("regulative" `isInfixOf`)

    -- P2f (LTS-VISUALISER §1.1c): the acts every path to a terminal state
    -- must traverse, as a reader sees them. @aContract@ in contracts.l4 is
    -- S delivers, then B pays, then one of three continuations, and breach
    -- is reachable from the very first deadline — so delivery dominates
    -- FULFILLED and nothing dominates BREACH.
    it "--dominators lists the acts on every path to each terminal state" $ do
      Output code sout _ <- runL4 bin ["state-graph", "--dominators", "examples/ok/contracts.l4"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("digraph" `notInfixOf`)
      let expected = unlines
            [ "aContract"
            , "  Every path to FULFILLED passes through:"
            , "    - PARTY S delivery (MUST, WITHIN 3)"
            , "  Every path to BREACH passes through: nothing in particular (there is more than one route)."
            ]
      sout `shouldSatisfy` (expected `isPrefixOf`)
      -- A single obligation: its act reaches FULFILLED, its deadline BREACH.
      sout `shouldSatisfy` (unlines
        [ "x"
        , "  Every path to FULFILLED passes through:"
        , "    - PARTY S delivery (MUST, WITHIN 3)"
        , "  Every path to BREACH passes through:"
        , "    - the deadline passing on PARTY S delivery (MUST, WITHIN 3)"
        ] `isInfixOf`)

    -- `z MEANS x ROR y` and `a MEANS z RAND z`: two instances of `z`, each
    -- fulfilled by either arm and breached by both timeouts, so `a` has more
    -- than one route to each ending. Until 2026-09-16 both branches were
    -- drawn onto one `z`, the fulfilment view sequenced it with itself, and
    -- the CLI answered "No path reaches FULFILLED" — exit 0, for a rule
    -- whose own #TRACE fixtures reach it.
    it "--dominators answers for a rule RANDed with itself, and never says No path reaches" $ do
      Output code sout _ <- runL4 bin ["state-graph", "--dominators", "examples/ok/contracts.l4"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("No path reaches" `notInfixOf`)
      sout `shouldSatisfy` (unlines
        [ "z"
        , "  Every path to FULFILLED passes through: nothing in particular (there is more than one route)."
        , "  Every path to BREACH passes through:"
        , "    - the deadline passing on PARTY S delivery (MUST, WITHIN 3)"
        , "    - the deadline passing on PARTY B payment n (MUST, WITHIN 5)"
        , "a"
        , "  Every path to FULFILLED passes through: nothing in particular (there is more than one route)."
        , "  Every path to BREACH passes through: nothing in particular (there is more than one route)."
        ] `isInfixOf`)

    it "--dominators --all-states answers for the intermediate states too" $ do
      Output code sout _ <- runL4 bin
        ["state-graph", "--dominators", "--all-states", "examples/ok/contracts.l4"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("\"initial\" is the start state" `isInfixOf`)
      -- Two things moved in this block on 2026-09-22 and neither is a change
      -- to what dominates what. The state NAME carries the obligation\'s
      -- @WITHIN@ ('L4.StateGraph.describeDeonton'), because without it the
      -- promissory note drew three of its six states under one string. And
      -- the act is printed by 'L4.Print.printActionPattern' now, which spells
      -- a binder bare: @price@ was @`price`@ here for one day, under a
      -- back-quote mark of the picture\'s own that also reached the BPMN task
      -- names. Which of @price@ and @n@ BINDS is said in the DOT, in a clause
      -- beside the act ('L4.StateGraph.labelBinds'); this view has no such
      -- clause and does not claim one.
      sout `shouldSatisfy` (unlines
        [ "  Every path to \"B must return WITHIN 10\" passes through:"
        , "    - PARTY S delivery (MUST, WITHIN 3)"
        , "    - PARTY B payment price (MUST, WITHIN 3, PROVIDED price AT LEAST 20)"
        , "    - the arm IF NOT (price EQUALS 20)"
        ] `isInfixOf`)

    it "without --dominators the DOT output is unchanged" $ do
      Output code sout _ <- runL4 bin ["state-graph", "examples/ok/contracts.l4"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("digraph" `isPrefixOf`)
      sout `shouldSatisfy` ("Every path" `notInfixOf`)

    -- The flag has no meaning for the DOT; taking it silently would print
    -- the graph as if it had been read.
    it "--all-states without --dominators is refused, not ignored" $ do
      Output code sout serr <- runL4 bin ["state-graph", "--all-states", "examples/ok/contracts.l4"]
      code `shouldSatisfy` (/= ExitSuccess)
      serr `shouldSatisfy` ("requires --dominators" `isInfixOf`)
      sout `shouldSatisfy` ("digraph" `notInfixOf`)

    -- The same answer, drawn: the DOT with the dominating edges heavy and
    -- captioned. S's delivery dominates aContract's FULFILLED (above), so
    -- its edge says so and nothing else about the drawing moves.
    it "--dominators --dot keeps the DOT and marks the acts on every path to a terminal" $ do
      Output code sout _ <- runL4 bin
        ["state-graph", "--dominators", "--dot", "examples/ok/contracts.l4"]
      Output _ plain _ <- runL4 bin ["state-graph", "examples/ok/contracts.l4"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("digraph" `isPrefixOf`)
      sout `shouldSatisfy` ("Every path" `notInfixOf`)
      sout `shouldSatisfy` ("S MUST delivery [3]\\non every path to FULFILLED" `isInfixOf`)
      sout `shouldSatisfy` ("penwidth=3" `isInfixOf`)
      plain `shouldSatisfy` ("penwidth" `notInfixOf`)
      -- A bare RAND / ROR branch edge (label "") is never marked: the list
      -- does not name it, so the picture does not either (the `z` and `a`
      -- graphs of this file have four such edges).
      sout `shouldSatisfy` ("[label=\"on every path" `notInfixOf`)
      sout `shouldSatisfy` ("[label=\"\\non every path" `notInfixOf`)
      -- Same graphs, same order: only the marked edges' lines differ.
      length (lines sout) `shouldSatisfy` (> length (lines plain))
      filter ("digraph" `isPrefixOf`) (lines sout) `shouldBe` filter ("digraph" `isPrefixOf`) (lines plain)

    it "--dot without --dominators is refused, and so is --dot with --all-states" $ do
      Output code1 sout1 serr1 <- runL4 bin ["state-graph", "--dot", "examples/ok/contracts.l4"]
      code1 `shouldSatisfy` (/= ExitSuccess)
      serr1 `shouldSatisfy` ("requires --dominators" `isInfixOf`)
      sout1 `shouldSatisfy` ("digraph" `notInfixOf`)
      Output code2 sout2 serr2 <- runL4 bin
        ["state-graph", "--dominators", "--dot", "--all-states", "examples/ok/contracts.l4"]
      code2 `shouldSatisfy` (/= ExitSuccess)
      serr2 `shouldSatisfy` ("cannot be combined" `isInfixOf`)
      sout2 `shouldSatisfy` ("digraph" `notInfixOf`)

    -- The caption defects of 2026-09-21\/22, one shape each, over
    -- 'captionFixture'. These are asserted HERE and could not be asserted
    -- anywhere else: no golden in the tree captures state-graph DOT output,
    -- and the review that found them ran the renderer by hand.
    --
    -- Each assertion names what it catches. A reader who moves one of these
    -- deliberately should be able to tell from the line above which claim
    -- about the picture they are giving up.
    it "draws an act, a binder, a deadline and a wrap the way the reader has to read them" $ do
      Output code sout _ <- runL4 bin ["state-graph", captionFixture]
      code `shouldBe` ExitSuccess

      -- Shape 1 — a suppressed caption never leaves a BLANK arrow. The inner
      -- obligation has no window, no guard, no opening, no binder and no join
      -- line, so there is nothing left once the node\'s copy is dropped and
      -- the restatement stands. A blank green arrow reads "it just goes
      -- there" where the arrow MEANS the act being performed, and it is
      -- indistinguishable from a junction\'s branch edge but for colour.
      -- This fixture has no junction, so no caption here may be empty at all.
      sout `shouldSatisfy` ("1 -> 2 [label=\"a MUST deliver (EXACTLY theChair)\"" `isInfixOf`)
      sout `shouldSatisfy` ("label=\"\"" `notInfixOf`)

      -- Shape 2 — the act is 'L4.Print.printActionPattern' and not a second
      -- printer. A hand-written one dropped the @EXACTLY@ the author wrote
      -- and the brackets round a compound pinned expression, so this read
      -- @pay base PLUS 1@ — which is @pay@ applied to three arguments.
      sout `shouldSatisfy` ("pay (EXACTLY (base" `isInfixOf`)
      sout `shouldSatisfy` ("pay base PLUS 1" `notInfixOf`)

      -- Shape 3 — a caption may name a deadline only when it is THE deadline
      -- that takes that arm. Here the act says @WITHIN 30@ and the barrier
      -- says @ONCE ALL HAVE WITHIN 10@: two clocks, one red arm, so naming
      -- either one is a precise claim that is wrong half the time. The bare
      -- word is vague and true. Both windows are still drawn, on the green
      -- edge, where they are not a claim about which fires.
      sout `shouldSatisfy` ("[label=timeout\n" `isInfixOf`)
      sout `shouldSatisfy` ("timeout [30]" `notInfixOf`)
      sout `shouldSatisfy` ("ONCE ALL HAVE WITHIN 10" `isInfixOf`)

      -- Shape 4 — the wrap breaks between tokens and never inside a
      -- back-quoted L4 name, which is ONE name that happens to contain
      -- spaces; breaking it makes the page assert a name the source has not
      -- got. Beside it, the binder clause: @sum@ is a 'L4.Syntax.PatVar' and
      -- any number discharges the act.
      sout `shouldSatisfy` ("`settle the account with` (EXACTLY" `isInfixOf`)
      sout `shouldSatisfy` ("the rule binds `sum`" `isInfixOf`)

      -- Shape 5 — the state NAME carries the obligation\'s window. Two
      -- obligations over one act pattern are told apart by nothing else, and
      -- the promissory note writes that shape three times.
      sout `shouldSatisfy` ("[label=\"theChair must pay 1 WITHIN 9\"" `isInfixOf`)

      -- Shape 6 — the binder clause is not the node\'s, so it survives the
      -- suppression that drops party, modal, act and window. It is the whole
      -- of what this arrow has left, and it says the one thing the act text
      -- cannot.
      sout `shouldSatisfy` ("1 -> 2 [label=\"the rule binds `amount`\"" `isInfixOf`)

      -- Shape 7 — and the counterpart, which is why the clause exists.
      -- @pay base@ and shape 6\'s @pay amount@ print identically, because
      -- 'L4.Print.printActionPattern' is re-emitting source and the source
      -- says a bare name in both. Only shape 6 binds; only shape 6 says so.
      sout `shouldSatisfy` ("MUST pay base [3]" `isInfixOf`)
      sout `shouldSatisfy` ("the rule binds `base`" `notInfixOf`)

      -- Shape 8 — an UNTERMINATED back-quoted run is not a name. It used to
      -- be glued into one token to the end of the line, so a single stray
      -- back quote in a string literal silently defeated the wrap for
      -- everything after it and the box grew with no diagnostic.
      sout `shouldSatisfy` ("after\\nit" `isInfixOf`)

    -- A hand-over into a rule whose body is a @CONSIDER@. Until 2026-12-14
    -- such a rule was no rule, so the @HENCE@ into it drew a dead-end state
    -- called @HENCE of ...@ and the map stopped there; measured on this very
    -- fixture, which draws two graphs with such a stub and none of the
    -- @after ...@ ones on that binary.
    it "follows a hand-over through a CONSIDER, one arrow per WHEN arm" $ do
      Output code sout _ <- runL4 bin ["state-graph", considerFixture]
      code `shouldBe` ExitSuccess

      -- Four rules are rules; the boolean @CONSIDER@ beside them is not.
      countInfix "digraph {" sout `shouldBe` 4
      sout `shouldSatisfy` ("the direction ends the matter" `notInfixOf`)

      -- No dead-end stub: the @HENCE@ into `after the direction` and the one
      -- into `after the order` both reach their rule's own junction.
      sout `shouldSatisfy` ("HENCE of" `notInfixOf`)
      sout `shouldSatisfy` ("CONSIDER: ONE OF" `isInfixOf`)

      -- Each arm says which value takes it. A constructor with a field is
      -- named by the constructor alone, and the @OTHERWISE@ arm by the
      -- negation of the arms above it.
      sout `shouldSatisfy` ("IF d IS dismiss" `isInfixOf`)
      sout `shouldSatisfy` ("IF d IS `refer back`" `isInfixOf`)
      sout `shouldSatisfy` ("IF o IS `remit to`" `isInfixOf`)
      sout `shouldSatisfy` ("IF o IS withdraw" `isInfixOf`)
      sout `shouldSatisfy` ("IF NOT (o IS `remit to`) AND NOT (o\\nIS withdraw)" `isInfixOf`)

    -- The same rule through the BPMN export. The inheritance is the point: the
    -- graph is what the exporter reads, so a @CONSIDER@ comes out as the
    -- exclusive gateway an @IF@ does, with its guards on the flows.
    it "exports a CONSIDER as an exclusive gateway with a guard on each flow" $ do
      Output code sout _ <- runL4 bin ["export", "bpmn", considerFixture, "--rule", "after the order"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("<bpmn:exclusiveGateway" `isInfixOf`)
      sout `shouldSatisfy` ("parallelGateway" `notInfixOf`)
      sout `shouldSatisfy` (">o IS `remit to`</bpmn:conditionExpression>" `isInfixOf`)
      sout `shouldSatisfy` (">o IS withdraw</bpmn:conditionExpression>" `isInfixOf`)

    -- N3 of the review of 2c64a4b8fe. Making a CONSIDER a rule gave a file that
    -- had one regulative rule a second, and `l4 export bpmn FILE` with no
    -- --rule then exited 1 where it had exported: a regression for a script.
    -- The default is the one rule no other rule of the file hands over to.
    it "exports the one rule nothing hands over to when no --rule is given" $ do
      Output code sout _ <- runL4 bin ["export", "bpmn", considerRootFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("Process_the_process" `isInfixOf`)
      -- it is the whole process, the CONSIDER's gateway included
      sout `shouldSatisfy` ("<bpmn:exclusiveGateway" `isInfixOf`)

    it "still asks for --rule when no rule, or several, is a root" $ do
      -- A loop through the CONSIDER fixture's four rules: each is handed over
      -- to by another, so none is a root.
      Output code1 _ serr1 <- runL4 bin ["export", "bpmn", considerFixture]
      code1 `shouldNotBe` ExitSuccess
      serr1 `shouldSatisfy` ("Pass --rule NAME" `isInfixOf`)
      -- Two rules that nothing hands over to.
      Output code2 _ serr2 <- runL4 bin ["export", "bpmn", captionFixture]
      code2 `shouldNotBe` ExitSuccess
      serr2 `shouldSatisfy` ("Pass --rule NAME" `isInfixOf`)

    -- R3 of the second review of the CONSIDER change. Which rule is handed over
    -- to was decided by comparing state names with rule names, and every graph
    -- starts in a state named `initial`.
    it "decides which rule is handed over to by the rule, not by a state's name" $ do
      -- `initial` hands over to `step`; `other` is unrelated: two roots.
      Output code1 _ serr1 <- runL4 bin ["export", "bpmn", rootInitialFixture]
      code1 `shouldNotBe` ExitSuccess
      serr1 `shouldSatisfy` ("Pass --rule NAME" `isInfixOf`)
      -- without `other`, `initial` is the one root and draws `step` inside it
      Output code2 sout2 _ <- runL4 bin ["export", "bpmn", rootInitialOnlyFixture]
      code2 `shouldBe` ExitSuccess
      sout2 `shouldSatisfy` ("Process_initial" `isInfixOf`)

    -- R2 of the second review: the default may never export a process that
    -- leaves another rule out. A loop of rules has no root, so a file with one
    -- unrelated rule beside a loop has exactly one root, and its process
    -- would silently drop the loop.
    it "does not default to a root whose process leaves another rule out" $ do
      Output code _ serr <- runL4 bin ["export", "bpmn", rootAndLoopFixture]
      code `shouldNotBe` ExitSuccess
      -- all three rules are named, so --rule can pick any of them
      serr `shouldSatisfy` ("Pass --rule NAME" `isInfixOf`)
      for_ ["`payment`", "`question`", "`reply`"] \r ->
        serr `shouldSatisfy` (r `isInfixOf`)

    -- R4 of the second review. The shadowed arm was drawn, and the dominators
    -- said every path to BREACH passes through an arm whose guard contradicts
    -- itself, for a rule that cannot breach.
    it "--dominators does not name an arm that can never run" $ do
      Output code sout _ <- runL4 bin ["state-graph", "--dominators", shadowedFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("AND o IS `remit to` `the Chair`" `notInfixOf`)
      -- and the same for a list: `h FOLLOWED BY t` already matches every
      -- non-empty list, so `h FOLLOWED BY EMPTY` after it never runs
      sout `shouldSatisfy` ("FOLLOWED BY EMPTY" `notInfixOf`)
      -- the shadowed arm was the only way to BREACH, so there is none to ask about
      sout `shouldSatisfy` ("BREACH" `notInfixOf`)

    -- N6 of the third review. A module whose rules hand over to each other in a
    -- loop (a CONSIDER that says `refer back`) has no root, so it needs --rule;
    -- on the base it had one rule and exported without. Refusing beats guessing
    -- which of the two is the process, so this pins the refusal, its message,
    -- and that --rule gets the process back.
    it "asks for --rule when a CONSIDER sends the process back to its start, and --rule exports it" $ do
      Output code _ serr <- runL4 bin ["export", "bpmn", loopBackFixture]
      code `shouldNotBe` ExitSuccess
      serr `shouldSatisfy` ("This module has 2 regulative rules" `isInfixOf`)
      serr `shouldSatisfy` ("Pass --rule NAME" `isInfixOf`)
      serr `shouldSatisfy` ("`the review`" `isInfixOf`)
      serr `shouldSatisfy` ("`after the review`" `isInfixOf`)
      Output code' sout _ <- runL4 bin ["export", "bpmn", loopBackFixture, "--rule", "the review"]
      code' `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("Process_the_review" `isInfixOf`)
      -- the CONSIDER is inside it, as the gateway the loop goes back through
      sout `shouldSatisfy` ("<bpmn:exclusiveGateway" `isInfixOf`)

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
    -- function was, though the file runs under `l4 run`. That each of the
    -- file's #TRACEs gives the answer it has in the file once printed is held
    -- in jl4-core-test (PrintRoundtripSpec).
    it "reads back a rule whose action has an EXACTLY or a constructor on an argument before the last" $ do
      Output code sout serr <- runL4 bin ["batch", batchActionArgsFixture, "--inputs", batchActionArgsInputs]
      let said = sout ++ "\n--- stderr ---\n" ++ serr
      code `shouldBe` ExitSuccess
      row <- case eitherDecode (BSL8.pack (concat (take 1 (reverse (lines sout))))) of
        Right v -> pure v
        Left e -> fail ("batch row is not JSON: " ++ e ++ "\n" ++ said)
      objField row "status" `shouldBe` Just (String "success")
      -- the exported function's answer is the row's last result: the file's
      -- #TRACEs, which a row runs too, come before it
      let results = case objField row "output" of
            Just (Array v) -> [ r | item <- toList v, Just r <- [objField item "result"] ]
            _ -> []
      (take 1 (reverse results) :: [Value]) `shouldBe` [Number 4]

    -- The checker names a call of a mixfix rule `_ added to _`, which nothing in the
    -- printed module defined, so one such call failed every row.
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

    -- `batch` re-prints the module through 'prettyLayout' and re-runs it per
    -- row, so the printer is on the correctness path here, not a cosmetic one.
    --
    -- Two mixfix operators sharing a head keyword used to collapse into the
    -- same printed text, because only the head keyword survived: this rule's
    -- `P AND NOT Q` became `P AND NOT P`. On unstable's binary this exact
    -- fixture returns `"status":"error"` with "multiple definitions for the
    -- identifier `the will`"; measured 2026-09-21.
    --
    -- Asserted HERE rather than in a corpus golden because no golden captures
    -- 'prettyLayout' output at all — which is precisely how the defect
    -- survived in `canon/sg/succession/sg-wills.l4`, whose printed form
    -- stack-overflowed while every golden stayed green (smucclaw/l4-ide#967).
    it "keeps two mixfix operators that share a head keyword apart when it re-prints" $ do
      Output code sout _ <- runL4 bin
        ["batch", batchMixfixSharedHead, "--inputs", batchMixfixSharedHeadJson]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("\"status\":\"success\"" `isInfixOf`)
      sout `shouldSatisfy` ("\"result\":true" `isInfixOf`)
      sout `shouldNotSatisfy` ("multiple definitions" `isInfixOf`)

    -- The same two operators, defined in a file the module imports. The printer
    -- stamps only the operators a module defines, so a call of an imported one
    -- printed by its head keyword and the two calls were one function: "multiple
    -- definitions for the identifier `foo`". A call prints with the words it was
    -- written with, whichever module defines the rule (smucclaw/l4-ide#968).
    it "keeps two imported mixfix operators that share a head keyword apart when it re-prints" $ do
      Output code sout _ <- runL4 bin
        ["batch", batchMixfixSharedHeadImported, "--inputs", batchMixfixSharedHeadImportedJson]
      code `shouldBe` ExitSuccess
      sout `shouldNotSatisfy` ("multiple definitions" `isInfixOf`)
      [ r | l <- lines sout, Right row <- [eitherDecode (BSL8.pack l) :: Either String Value]
          , Just (Array os) <- [objField row "output"], o <- toList os, Just r <- [objField o "result"] ]
        `shouldBe` [Number 12, Number 75]

    -- A multi-clause group prints as the clauses the drafter wrote. Printed
    -- from what they compile to, a name the compiler made up was written out
    -- as source, and a drafter's definition of the same text captured it:
    -- each of the first three answered differently with status "success".
    describe "re-prints a multi-clause group as its clauses" $ do
      let results args = do
            Output code sout _ <- runL4 bin (["batch"] <> args)
            code `shouldBe` ExitSuccess
            pure [ (objField row "status", outResult row)
                 | l <- lines sout
                 , Right row <- [eitherDecode (BSL8.pack l) :: Either String Value]
                 ]
          outResult row = case objField row "output" of
            Just (Array os) | [o] <- toList os -> objField o "result"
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
      -- Printed from the source text instead, the next four answered
      -- differently or did not parse: a ditto resolved against the printer's
      -- line, operators lost their precedence, tabs did not re-parse.
      it "keeps what a ditto in a clause body copies" $
        results [batchClausesDitto, "--inputs", batchClausesColours]
          >>= (`shouldBe` map ok [Number 1, Number 0, Number 0])
      it "keeps what a ditto in a clause head copies" $
        results [batchClausesDittoHead, "--inputs", batchClausesB]
          >>= (`shouldBe` map ok [Number 1, Number 2])
      it "keeps the precedence of declared infix operators in a clause body" $
        results [batchClausesFixity, "--inputs", batchClausesColours]
          >>= (`shouldBe` map ok [Number 7, Number 7, Number 0])
      -- Clauses indented with tabs are refused now, not read: the lexer gives a
      -- tab outside a string, a comment and an annotation its own error ("parse/tab-character"),
      -- one for each run of tabs, so four here, and batch answers no row.
      it "refuses clauses indented with tabs, naming each run of tabs" $ do
        Output code sout serr <- runL4 bin ["batch", batchClausesTabs, "--inputs", batchClausesColours]
        code `shouldBe` ExitFailure 1
        sout `shouldNotSatisfy` ("success" `isInfixOf`)
        length (filter ("Code:     parse/tab-character" `isPrefixOf`) (tails serr)) `shouldBe` 4
      -- A string that spans lines keeps the later lines as the source wrote
      -- them: printed back as source, its line break is written as an escape
      -- (#1028), so the printer's indentation cannot enter the string. `l4 run`
      -- gives "a\n      b".
      it "keeps a string that spans lines in a clause body" $ do
        results [batchClausesString, "--inputs", batchClausesColours]
          >>= (`shouldBe` map ok [String "a\n      b", String "z", String "z"])

    it "serializes a #TRACE breach with correctly-labeled fields" $ do
      -- exit 0 proves the #TRACE AT/WITH pretty-printer round-trip: batch
      -- re-prints the module and re-parses it once per input row.
      Output code sout serr <- runL4 bin
        ["batch", breachTraceFixture, "--inputs", breachInputsFixture]
      code `shouldBe` ExitSuccess
      -- DeadlineMissed labels must follow the constructor slots:
      --   event party/action/timestamp, obligated party, obligation action,
      --   deadline (see L4.Evaluate.ValueLazyJSON).
      let expectedFragments =
            [ "\"type\":\"deadline_missed\""
            , "\"eventParty\":\"Bob\""
            , "\"eventAction\":\"ping\""
            , "\"timestamp\":15"
            , "\"obligatedParty\":\"Alice\""
            -- the blame set (R-T3): the scalars describe the anchoring
            -- failure, the arrays every failure; a single obligation's breach
            -- names one party once, and it is the anchor
            , "\"obligatedParties\":[\"Alice\"]"
            , "\"obligationAction\":\"MUST pay 100\""
            , "\"deadline\":10"
            , "\"anchor\":0"
            , "\"failures\":[{"
            -- A party and an action that carry data are written with their
            -- field names, as they are in a `result`. Each fragment leans on
            -- the order in which the keys are written (alphabetical), so that
            -- it names the place it is in. The last one also leans on the
            -- declared failure's observed instant being 0, which tells the
            -- failure apart from the breach's own party and reason.
            -- the event that revealed a miss
            , "\"eventAction\":{\"pay\":{\"amount\":1100}}"
            , "\"eventParty\":{\"Firm\":{\"name\":\"Acme\"}}"
            -- a missed deadline of such a party: the array, the scalar, the failure
            , "\"obligatedParties\":[{\"Firm\":{\"name\":\"Acme\"}}]"
            , "\"obligatedParty\":{\"Firm\":{\"name\":\"Acme\"}}"
            , "\"party\":{\"Firm\":{\"name\":\"Acme\"}},\"type\":\"deadline_missed\""
            -- an explicit breach by such a party: the array and scalar, the failure
            , "\"parties\":[{\"Firm\":{\"name\":\"Acme\"}}],\"party\":{\"Firm\":{\"name\":\"Acme\"}},\"reason\":\"did not pay\""
            , "\"observed\":0,\"party\":{\"Firm\":{\"name\":\"Acme\"}},\"reason\":\"did not pay\",\"type\":\"explicit_breach\""
            ]
      for_ expectedFragments \frag ->
        unless (frag `isInfixOf` sout) $
          expectationFailure $
            "Expected batch stdout to contain " ++ show frag
            ++ "\n--- stdout ---\n" ++ sout
            ++ "\n--- stderr ---\n" ++ serr
      -- The old mislabeled fields and the derived-Show AST blob must be gone.
      -- Nor may a party or an action that carries data be written by position,
      -- as the `ToJSON` instance of a breach writes it.
      let forbiddenFragments =
            [ "\"now\":", "\"elapsed\":", "\"limit\":", "MkAction"
            , "\"pay\":[1100]", "\"Firm\":[\"Acme\"]" ]
      for_ forbiddenFragments \frag ->
        unless (not (frag `isInfixOf` sout)) $
          expectationFailure $
            "Expected batch stdout NOT to contain " ++ show frag
            ++ "\n--- stdout ---\n" ++ sout

    it "says on stderr which annotation line it ignored, and still runs the exports it found" $ do
      Output code sout serr <- runL4 bin ["batch", batchIgnoredAnnotation, "--inputs", batchIgnoredAnnotationJson]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("\"status\":\"success\"" `isInfixOf`)
      serr `shouldSatisfy` ("Unknown annotation `@exprot`" `isInfixOf`)
      serr `shouldSatisfy` ("Did you mean `@export`?" `isInfixOf`)
      -- where it is: the file, the line and the column
      serr `shouldSatisfy` ("batch-ignored-annotation.l4:6:1" `isInfixOf`)

    it "says why a module has no exports when its only @export is misspelt" $ do
      Output code sout serr <- runL4 bin ["batch", batchIgnoredAnnotationOnly, "--inputs", batchIgnoredAnnotationJson]
      code `shouldSatisfy` (/= ExitSuccess)
      sout `shouldSatisfy` ("no @export functions found" `isInfixOf`)
      serr `shouldSatisfy` ("Did you mean `@export`?" `isInfixOf`)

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

    it "writes results to a file with --output" $ withSystemTempDirectory "l4-batch-out" \tmp -> do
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

    -- A value is read by the type its input declares. The merge of main into
    -- unstable (d543d8531) dropped main's `coerceInputTypes` as "superseded by
    -- inferCsvCell", which types a CSV cell by how it looks and knows nothing of
    -- JSON or YAML, so each of these answered with status "error".
    describe "reads a value by the type its input declares" $ do
      let rowsOf args = do
            Output code sout _ <- runL4 bin (["batch"] <> args <> ["--continue-on-error"])
            pure ( code
                 , sout
                 , [ row | l <- map (filter (/= '\r')) (lines sout)
                         , Right row <- [eitherDecode (BSL8.pack l) :: Either String Value] ] )
          resultOf row = fst (resultAndPresumed row)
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

      -- Assumed, not ruled: JSON and YAML carry their own types, so a number
      -- sent for a STRING input is an error, as it is on main.
      it "still refuses a JSON number for a STRING input" $ do
        (code, _, rows) <- rowsOf [batchCodeFixture, "--inputs", batchDeclaredNumberForStringJson]
        code `shouldSatisfy` (/= ExitSuccess)
        map (`objField` "status") rows `shouldBe` [Just (String "error")]

      it "leaves text that is not a number alone, so the error names the value" $ do
        -- `age` is readable and `income` is not. The error is about `lots`;
        -- before, it was about the `25` that came first.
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
      let csvRows entry csv = rowsOf [batchDeclaredText, "-e", entry, "--inputs", csv]
      it "reads a CSV cell for a choice input as the name written" $ do
        (code, _, rows) <- csvRows "echo answer" batchDeclaredTextAnswers
        code `shouldBe` ExitSuccess
        map statusAndResult rows `shouldBe` map (succeeded . String) ["yes", "no", "dunno"]

      it "reads a CSV cell for a MAYBE choice input as the name written, and a blank one as left out" $ do
        -- the second row is a quoted "", a cell that is blank (T3c)
        (code, _, rows) <- csvRows "echo optional answer" batchDeclaredTextOptional
        code `shouldBe` ExitSuccess
        map statusAndResult rows `shouldBe` map (succeeded . String) ["yes", "none", "dunno"]

      it "reads a CSV cell for a DATE input as text, so a bad date is reported as one" $ do
        (code, _, rows) <- csvRows "echo date" batchDeclaredTextDates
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
        (code, _, rows) <- csvRows "echo year" batchDeclaredTextSynonyms
        code `shouldBe` ExitSuccess
        map statusAndResult rows `shouldBe` [succeeded (Number 2026)]

      -- A MAYBE input is read by the type it wraps, so "25" is 25 for a MAYBE
      -- NUMBER. Nothing tested that, and a build that stopped looking through
      -- MAYBE would have passed every other test here.
      it "reads text for a MAYBE NUMBER input as the number it spells, and refuses text that is not one" $ do
        (code, _, rows) <- rowsOf [batchMaybeFixture, "--inputs", batchMaybeTextJson]
        code `shouldSatisfy` (/= ExitSuccess)
        map (`objField` "status") rows `shouldBe` map (Just . String) ["success", "error", "success"]
        case rows of
          [text, notANumber, number] -> do
            fst (resultAndPresumed text)   `shouldBe` Just (Number 25)
            fst (resultAndPresumed number) `shouldBe` Just (Number 25)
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
            -- the run's words name where the value sat (decided by Claude
            -- 2026-12-04, pending Meng's review)
            show (objField malformed "diagnostics") `shouldSatisfy` ("Expected a `Payment` for field 'p' written as the name of a constructor" `isInfixOf`)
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
            -- the field is named by its path from the input, as unstable's
            -- readers name it (sync of main into unstable, 2026-12-04)
            show (objField tagged "diagnostics") `shouldSatisfy` ("Missing required field 'r.amount'" `isInfixOf`)
          other -> expectationFailure ("expected 2 rows, got " ++ show (length other))

      -- A type whose only constructor is named like it and carries no fields is
      -- read as its name, the form the schemas publish (assumed, not ruled;
      -- review of #779, 2026-11-19). On main {} was read as it too; on
      -- unstable {} is "not known", for this type as for any other (ruling T3,
      -- IMPLICIT-PROPS-DESIGN.md), and is refused (decided by Claude
      -- 2026-12-04, pending Meng's review).
      it "reads a fieldless type named like its constructor as its name, and refuses {} as not known" $ do
        (_, _, rows) <- rowsOf [batchUnitFixture, "--inputs", batchUnitJson]
        map (`objField` "status") rows `shouldBe` map (Just . String) ["success", "error", "error"]
        map resultOf (take 1 rows) `shouldBe` [Just (Number 1)]
        case drop 1 rows of
          (emptyRow : _) -> show (objField emptyRow "diagnostics") `shouldSatisfy` ("Field 'u' is {}, which means the value is not known" `isInfixOf`)
          [] -> expectationFailure "expected 3 rows"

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
          [tagged] -> show (objField tagged "diagnostics") `shouldSatisfy` ("Missing required field 'h.amount'" `isInfixOf`)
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
          -- the run's words name where the value sat, the input or the
          -- record's field (decided by Claude 2026-12-04, pending Meng's review)
          forM_ (zip ["\\\"Lodger\\\"", "5", "true"] (drop 2 rows)) \(given, row) -> do
            show (objField row "diagnostics") `shouldSatisfy` ("Expected a `Party` for field '" `isInfixOf`)
            show (objField row "diagnostics") `shouldSatisfy`
              (("' written as one of the strings \\\"Landlord\\\", \\\"Tenant\\\", the names of its constructors, but got: " <> given) `isInfixOf`)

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
            -- and the first row, the text `abc`, is the one refused
            take 1 (map outcome through) `shouldBe` ["refused"]
            show (map (`objField` "diagnostics") (take 1 through)) `shouldSatisfy` ("field 'y'" `isInfixOf`)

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

    -- Ruled 2026-10-12: a blank CSV cell (empty, spaces only, or a quoted "")
    -- is absent, and `l4 batch` reads a CSV file with its own reader, not
    -- cassava's `decodeByName`, which drops every record that parses to one
    -- empty field. These are the shapes where the two readers differ.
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
        -- the message says what the reader would otherwise have done, which is
        -- to take the input's default
        let reason = ", so the row is refused: a cell missing from a short row would otherwise"
                     <> " take its default, and a long row's extra cells would be dropped"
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

    it "refuses a choice-type input it cannot decode, instead of answering OTHERWISE" $ do
      -- Rows: "Square", a Circle written {"Circle": {"size": 3}}, "Bogus",
      -- "Circle" (it carries a field, so it is written tagged) and 42. Before
      -- #1012 the last four decoded to NOTHING or to themselves, reached the
      -- fixture's OTHERWISE, and came back "status":"success" with the answer
      -- "other". Since #779 (wire-form card J1, option A; HATBOX) the second is
      -- a Circle, which the fixture answers "other".
      Output code sout _ <-
        runL4 bin ["batch", batchChoiceFixture, "--inputs", batchChoiceJson, "--continue-on-error"]
      code `shouldSatisfy` (/= ExitSuccess)
      let rows = filter (not . all isSpace) (lines sout)
      length rows `shouldBe` 5
      case rows of
        (sq : circle : refused) -> do
          sq `shouldSatisfy` ("\"result\":\"square\"" `isInfixOf`)
          sq `shouldSatisfy` ("\"status\":\"success\"" `isInfixOf`)
          circle `shouldSatisfy` ("\"result\":\"other\"" `isInfixOf`)
          circle `shouldSatisfy` ("\"status\":\"success\"" `isInfixOf`)
          length refused `shouldBe` 3
          flip mapM_ refused $ \r -> do
            r `shouldSatisfy` ("for field 's'" `isInfixOf`)
            r `shouldSatisfy` (not . ("\"other\"" `isInfixOf`))
        _ -> expectationFailure "l4 batch printed fewer than two rows"
      sout `shouldSatisfy` ("The constructor `Circle` carries fields, so it is written {\\\"Circle\\\": {its fields}} for field 's'" `isInfixOf`)
      sout `shouldSatisfy` ("Expected a `Shape` for field 's' written as the name of a constructor that carries no fields (Square) or as {\\\"<constructor>\\\": {its fields}} for one that does (Circle), but got: \\\"Bogus\\\"" `isInfixOf`)

    it "writes a DATETIME result as RFC 3339 in UTC, and reads that text, an offset and the older \"... UTC\" text of jl4-service back as a fact" $ do
      -- #1085: the result was the object {"timezone": ..., "utc": ...}, which
      -- neither l4 batch nor JSONDECODE reads. Now it is a string, and the
      -- string, given back as a row, is read as the same instant; so is the
      -- "2026-01-31 10:30:00 UTC" text jl4-service answered with before card W1 (its
      -- fraction of a second is kept), and a time with an offset.
      let resultOf file = do
            Output code sout _ <- runL4 bin ["batch", batchDatetimeFixture, "--inputs", file]
            code `shouldBe` ExitSuccess
            sout `shouldSatisfy` ("\"status\":\"success\"" `isInfixOf`)
            pure sout
      fromIso <- resultOf batchDatetimeIso
      fromIso `shouldSatisfy` ("\"result\":\"2026-01-31T10:30:00Z\"" `isInfixOf`)
      fromIso `shouldSatisfy` (not . ("\"timezone\"" `isInfixOf`))
      fromService <- resultOf batchDatetimeService
      fromService `shouldSatisfy` ("\"result\":\"2026-01-31T10:30:00Z\"" `isInfixOf`)
      -- a year before 1000 keeps its four digits, as RFC 3339 has it; the
      -- writer used formatTime's %Y, which wrote "99-01-31T10:30:00Z"
      fromOld <- resultOf batchDatetimeYear99
      fromOld `shouldSatisfy` ("\"result\":\"0099-01-31T10:30:00Z\"" `isInfixOf`)

    it "reads a fraction of a second after \"... UTC\" and a time with an offset, and refuses an abbreviation after a space and a UTC with an offset after it" $ do
      -- Rows: "2026-01-31 10:30:00.5 UTC" and "2026-01-31T18:30:00+08:00",
      -- which are read, then "2026-01-31 10:30:00 CST" and
      -- "2026-01-31T10:30:00 UTC+8", which are not (#1085). Until card Z1b
      -- the last row was "2026-01-31T10:30:00 UTC", which was refused
      -- because only a space and no T before the time was read with a space and
      -- UTC after it; jl4-service's direct path read it, so it is read now.
      Output code sout _ <-
        runL4 bin ["batch", batchDatetimeFixture, "--inputs", batchDatetimeMore, "--continue-on-error"]
      code `shouldSatisfy` (/= ExitSuccess)
      let rows = filter (not . all isSpace) (lines sout)
      length rows `shouldBe` 4
      case rows of
        [fraction, offset, abbreviation, afterT] -> do
          -- the fraction is kept, and the offset is turned into UTC
          fraction `shouldSatisfy` ("\"result\":\"2026-01-31T10:30:00.5Z\"" `isInfixOf`)
          offset   `shouldSatisfy` ("\"result\":\"2026-01-31T10:30:00Z\"" `isInfixOf`)
          flip mapM_ [abbreviation, afterT] $ \r -> do
            r `shouldSatisfy` ("Could not parse datetime string" `isInfixOf`)
            r `shouldSatisfy` (not . ("\"result\":\"" `isInfixOf`))
        _ -> expectationFailure "l4 batch did not print the four rows"

    it "reads a DATETIME on the document's clock: Z and an offset, a zone's name, and a time with no zone" $ do
      -- Card Z1b, option B: the instant is the one the text names; the zone is
      -- the one the text names by name, or else the document's (Etc/UTC when it
      -- declares none); a time with no zone and no offset is a clock time in the
      -- document's zone. The result is the local hour, so the zone shows:
      -- 10:30 UTC is hour 18 in Singapore and hour 10 in UTC.
      let hoursOf fixture = do
            Output code sout _ <- runL4 bin ["batch", fixture, "--inputs", batchZoneRows]
            code `shouldBe` ExitSuccess
            let rows = filter (not . all isSpace) (lines sout)
            length rows `shouldBe` 6
            pure rows
          hoursShown rows hs =
            flip mapM_ (zip rows hs) $ \(r, h) -> r `shouldSatisfy` (("\"result\":" <> show (h :: Int) <> ",") `isInfixOf`)
      -- Z, +08:00, no zone, Tokyo's clock, a name in brackets, the older answer text
      singapore <- hoursOf batchZoneSingapore
      hoursShown singapore [18, 10, 10, 10, 23, 18]
      none <- hoursOf batchZoneNone
      hoursShown none [10, 2, 10, 10, 23, 10]

    it "refuses a time with no zone that the document's zone skips or has twice, and reads one it has once" $ do
      -- America/Chicago: 2026-03-08 02:30 does not exist (the clocks go from
      -- 02:00 to 03:00), and 2026-11-01 01:30 occurs twice (they go from 02:00
      -- back to 01:00). A refusal is never a wrong time (D2, decided by Claude
      -- 2026-12-05, pending Meng's review).
      Output code sout _ <-
        runL4 bin ["batch", batchZoneChicago, "--inputs", batchZoneChicagoRows, "--continue-on-error"]
      code `shouldSatisfy` (/= ExitSuccess)
      let rows = filter (not . all isSpace) (lines sout)
      length rows `shouldBe` 3
      case rows of
        [summer, skipped, twice] -> do
          summer  `shouldSatisfy` ("\"result\":23," `isInfixOf`)
          skipped `shouldSatisfy` ("does not exist in America/Chicago" `isInfixOf`)
          twice   `shouldSatisfy` ("occurs twice in America/Chicago" `isInfixOf`)
          flip mapM_ [skipped, twice] $ \r ->
            r `shouldSatisfy` (not . ("\"result\":\"" `isInfixOf`))
        _ -> expectationFailure "l4 batch did not print the three rows"

    it "reads a DATE and refuses a DATE with a time after it, as TODATE does" $ do
      -- Rows: "2026-01-31", which is read, then "2026-01-31T10:30:00Z",
      -- "2026-01-31 10:30:00 EST" and "2026-01-31 10:30", which are not.
      -- Main's JSONDECODE read the date written; unstable's refused it, and
      -- so does this one, which l4 batch reads its inputs with (decided by
      -- Claude 2026-12-05, pending Meng's review, when main was merged in).
      Output code sout _ <-
        runL4 bin ["batch", batchDateWithTimeFixture, "--inputs", batchDateWithTimeJson, "--continue-on-error"]
      code `shouldSatisfy` (/= ExitSuccess)
      let rows = filter (not . all isSpace) (lines sout)
      length rows `shouldBe` 4
      case rows of
        (plain : withTime) -> do
          plain `shouldSatisfy` ("\"status\":\"success\"" `isInfixOf`)
          plain `shouldSatisfy` ("2026-01-31" `isInfixOf`)
          flip mapM_ withTime $ \r -> do
            r `shouldSatisfy` ("Could not parse date string" `isInfixOf`)
            r `shouldSatisfy` (not . ("\"result\":\"" `isInfixOf`))
        _ -> expectationFailure "l4 batch did not print the four rows"

    it "reads a TIME as TOTIME does, or with fields of one digit, and refuses one followed by Z, an offset or a zone's name" $ do
      -- Rows: "14:30", "14:30:15.5" and "1:5", which are read, then
      -- "14:30:00Z", "14:30:00 UTC", "14:30:00+08:00", "23:30:00-05:00" and
      -- "14:30:00 Asia/Singapore", which are not. Main's JSONDECODE read the
      -- clock written and left the zone out; unstable's refused it, as TOTIME
      -- does, and so does this one, which l4 batch reads its inputs with
      -- (review of the sync of main, 2026-12-05).
      Output code sout _ <-
        runL4 bin ["batch", batchTimeWithZoneFixture, "--inputs", batchTimeWithZoneJson, "--continue-on-error"]
      code `shouldSatisfy` (/= ExitSuccess)
      let rows = filter (not . all isSpace) (lines sout)
      length rows `shouldBe` 8
      case splitAt 3 rows of
        (readRows, zoned) -> do
          flip mapM_ (zip readRows ["\"14:30:00\"", "\"14:30:15.5\"", "\"01:05:00\""]) $ \(r, answer) -> do
            r `shouldSatisfy` ("\"status\":\"success\"" `isInfixOf`)
            r `shouldSatisfy` (answer `isInfixOf`)
          flip mapM_ zoned $ \r -> do
            r `shouldSatisfy` ("Could not parse time string" `isInfixOf`)
            r `shouldSatisfy` (not . ("\"result\":\"" `isInfixOf`))

    it "decodes an EITHER input written as {\"LEFT\": [x]} or {\"RIGHT\": [x]}, and refuses every other JSON" $ do
      -- Rows: {"RIGHT": [5]}, {"LEFT": ["no"]}, then eleven that are refused:
      -- the bare {"RIGHT": 5}, two values in the array, both keys, a payload
      -- of the wrong type, "RIGHT", 5, an empty array, a lower-case key, a
      -- null payload, and null and {} for the whole input.
      -- The typed decoder had no case for a type of two type arguments, so
      -- each row took the untyped decode: NOTHING for an object, the string or
      -- the number itself, none of them an EITHER (#1084). The first two are
      -- the form ruled for the wire (J3, option B); the rest are refused.
      -- The rule returns what the EITHER holds, so the first two rows also
      -- show that the value was decoded and not only the side.
      Output code sout _ <-
        runL4 bin ["batch", batchEitherInputFixture, "--inputs", batchEitherInputJson, "--continue-on-error"]
      code `shouldSatisfy` (/= ExitSuccess)
      let rows = filter (not . all isSpace) (lines sout)
      length rows `shouldBe` 13
      case rows of
        [right, left, bare, two, both, wrongType, side, number, emptyArray, lowerCase, nullPayload, nullInput, emptyInput] -> do
          right `shouldSatisfy` ("\"result\":\"right 5\"" `isInfixOf`)
          left  `shouldSatisfy` ("\"result\":\"left no\"" `isInfixOf`)
          -- {"RIGHT": ["x"]} and {"RIGHT": [null]}: the form is right, and the
          -- value is not a NUMBER; the field is named by its place in the JSON
          wrongType   `shouldSatisfy` ("Expected JSON number for field 'e.RIGHT[0]' but got:" `isInfixOf`)
          nullPayload `shouldSatisfy` ("Expected JSON number for field 'e.RIGHT[0]' but got: null" `isInfixOf`)
          -- the bare payload, two values, both keys, "RIGHT", 5, an empty
          -- array and a lower-case key are not the form: l4 batch refuses an
          -- EITHER input in any other form by name before the row is run (#779)
          flip mapM_ [bare, two, both, side, number, emptyArray, lowerCase] $ \r ->
            r `shouldSatisfy` ("Field 'e': an EITHER is written {" `isInfixOf`)
          -- null and {} for the whole input are "not known" before the
          -- EITHER is looked at, so the message names the field, not the form
          nullInput  `shouldSatisfy` ("Field 'e' is null, which means the value is not known" `isInfixOf`)
          emptyInput `shouldSatisfy` ("Field 'e' is {}, which means the value is not known: supply a value" `isInfixOf`)
          flip mapM_ [bare, two, both, wrongType, side, number, emptyArray, lowerCase, nullPayload, nullInput, emptyInput] $ \r ->
            r `shouldSatisfy` (not . ("\"result\":\"" `isInfixOf`))
        _ -> expectationFailure "l4 batch did not print the thirteen rows"

    it "reads {} for an EITHER input as not known: refused for an EITHER, NOTHING for a MAYBE, and --validate-only agrees" $ do
      -- l4 batch's check of an EITHER input's form (#779) refused a {} as a
      -- wrong form, a MAYBE's included, where a {} is a value that is not
      -- known for any input (review M2): NOTHING for a MAYBE, and refused,
      -- naming the field, for anything else (decided by Claude 2026-12-05,
      -- pending Meng's review). Rows: {} for the EITHER; {} for the MAYBE.
      let rowsOf args = do
            Output _ sout _ <- runL4 bin (["batch", batchEitherMaybeFixture, "--inputs", batchEitherMaybeJson, "--continue-on-error"] <> args)
            pure (filter (not . all isSpace) (lines sout))
      ran <- rowsOf []
      validated <- rowsOf ["--validate-only"]
      case (ran, validated) of
        ([refused, nothing], [invalid, valid]) -> do
          let notKnown = "Field 'e' is {}, which means the value is not known: supply a value"
          refused `shouldSatisfy` (notKnown `isInfixOf`)
          invalid `shouldSatisfy` (notKnown `isInfixOf`)
          nothing `shouldSatisfy` ("\"result\":\"nothing\"" `isInfixOf`)
          valid `shouldSatisfy` ("\"status\":\"valid\"" `isInfixOf`)
        _ -> expectationFailure ("expected two rows in each mode, got " ++ show (length ran, length validated))

    it "refuses with --validate-only a row the run refuses for a choice type, with the run's words" $ do
      -- #1086: --validate-only judged only NUMBER, BOOLEAN and STRING, so a
      -- name that is no constructor of an enumeration was called valid and the
      -- run refused it. Rows: one that is fine, then a bad name for an input,
      -- for a record's field, for an element of a list and for a MAYBE, and a
      -- number where a name belongs. Each refused row says, in both modes,
      -- the same thing about the same place.
      let rowsOf args = do
            Output _ sout _ <- runL4 bin (["batch", batchEnumValidateFixture, "--inputs", batchEnumValidateJson] <> args)
            let rows = filter (not . all isSpace) (lines sout)
            length rows `shouldBe` 6
            pure rows
          -- the run's words since #779 ('jsonValueToEnumeration')
          refusal :: String -> String -> String
          refusal loc shown =
            "Expected a `Party` for field '" <> loc <> "' written as one of the strings \\\"Landlord\\\", \\\"Tenant\\\", the names of its constructors, but got: " <> shown
          lodger :: String
          lodger = "\\\"Lodger\\\""
          refusals =
            [ refusal "p" lodger
            , refusal "l.payer" lodger
            , refusal "l.guests[1]" lodger
            , refusal "l.proxy" lodger
            , refusal "p" "1"
            ]
      validated <- rowsOf ["--validate-only", "--continue-on-error"]
      ran       <- rowsOf ["--continue-on-error"]
      case (validated, ran) of
        (v0 : vs, r0 : rs) -> do
          v0 `shouldSatisfy` ("\"status\":\"valid\"" `isInfixOf`)
          r0 `shouldSatisfy` ("\"status\":\"success\"" `isInfixOf`)
          flip mapM_ (zip3 refusals vs rs) $ \(msg, v, r) -> do
            v `shouldSatisfy` ("\"status\":\"invalid\"" `isInfixOf`)
            v `shouldSatisfy` (msg `isInfixOf`)
            r `shouldSatisfy` (msg `isInfixOf`)
        _ -> expectationFailure "l4 batch printed no rows"

    it "decodes a constructor of a choice type declared under a section by its bare name" $ do
      -- "Red" is what JSONENCODE writes for Red, and what a request sends;
      -- the constructor is stored as `Part A.Red`. Before #947's fix every
      -- row answered FALSE, success; after #1012 alone, every row was refused.
      Output code sout _ <- runL4 bin ["batch", batchSectionEnumFixture, "--inputs", batchSectionEnumJson]
      code `shouldBe` ExitSuccess
      case filter (not . all isSpace) (lines sout) of
        [red, blue] -> do
          red  `shouldSatisfy` ("\"result\":true" `isInfixOf`)
          blue `shouldSatisfy` ("\"result\":false" `isInfixOf`)
        rows -> expectationFailure ("expected 2 rows, got " ++ show (length rows) ++ ":\n" ++ sout)

    it "keeps a line break inside a string literal as it is written" $ do
      -- batch runs the re-printed module; before #1028 the newline came back
      -- followed by the body's indentation ("line\\n  next"), status success.
      Output code sout _ <- runL4 bin ["batch", batchLineBreakFixture, "--inputs", batchLineBreakJson]
      code `shouldBe` ExitSuccess
      case filter (not . all isSpace) (lines sout) of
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

    -- An ASSUME the export reads is a schema field, not a call argument.
    -- Before: the batch wrapper applied the export to every schema field
    -- positionally ("f expects 1 argument, but you are applying it to 2").
    it "binds a directly-read ASSUME by name, not as a positional argument" $ do
      env <- jsonEnvelope bin ["batch", batchAssumeDirectFixture, "--inputs", batchAssumeFullJson]
      objField env "status" `shouldBe` Just (String "success")
      Output _ sout _ <- runL4 bin ["batch", batchAssumeDirectFixture, "--inputs", batchAssumeFullJson]
      sout `shouldSatisfy` ("\"result\":21" `isInfixOf`)

    -- The read-set is transitive: an ASSUME read only by a helper the
    -- export calls is still a required field. Before: the schema was one
    -- body deep, so --validate-only accepted a row without it and
    -- evaluation then got stuck on "an assumed term".
    it "validate-only rejects a row missing an ASSUME read only by a helper" $ do
      Output code sout _ <-
        runL4 bin [ "batch", batchAssumeHelperFixture, "--inputs", batchAssumeMissingJson
                  , "--validate-only" ]
      code `shouldSatisfy` (/= ExitSuccess)
      sout `shouldSatisfy` ("\"status\":\"invalid\"" `isInfixOf`)
      sout `shouldSatisfy` ("Missing required field: 'x'" `isInfixOf`)

    it "evaluates through a helper that reads a supplied ASSUME" $ do
      env <- jsonEnvelope bin ["batch", batchAssumeHelperFixture, "--inputs", batchAssumeFullJson]
      objField env "status" `shouldBe` Just (String "success")
      Output _ sout _ <- runL4 bin ["batch", batchAssumeHelperFixture, "--inputs", batchAssumeFullJson]
      sout `shouldSatisfy` ("\"result\":22" `isInfixOf`)

    -- Regression tests for target T11 (CLI injection / corruption).
    it "escapes payloads with backslashes, quotes and control chars (no lexer break)" $ do
      -- The payload holds a Windows path, embedded quotes, a newline, a tab,
      -- an apostrophe, braces and a percent sign. This pins the LOUD half of
      -- the escaping only: `echoFixed` ignores its payload, so a quote-only
      -- escaper fails here just because an unescaped `"` ends the wrapper's
      -- string literal early and the wrapper no longer lexes. A backslash, a
      -- tab or a line break does not break the lexing, and is pinned by the
      -- next test.
      env <- jsonEnvelope bin ["batch", batchEscapeFixture, "--inputs", batchEscapeInput]
      objField env "status" `shouldBe` Just (String "success")

    -- The silent half. With a quote-only escaper a backslash reaches the lexer
    -- unescaped, which reads it as the start of an escape of its own, so the
    -- rule is handed JSON that is not the JSON that was sent, and the row is
    -- still a success. Measured on the old escaper: `\u0041` (a backslash, then
    -- u0041) comes back as `A`, `\\n` (two backslashes and an n) as a backslash
    -- and an n, and a Windows path, a tab and a line break as null.
    -- `echoCode` returns its input, so a payload the wrapper changed shows as a
    -- result that is not the one sent.
    it "hands every payload to the rule and back unchanged: backslashes, tabs, line breaks, escape-looking text" $ do
      Output code sout _ <-
        runL4 bin ["batch", batchCodeFixture, "--inputs", batchEscapeRoundtripJson, "--continue-on-error"]
      let rows = [ row | l <- map (filter (/= '\r')) (lines sout)
                       , Right row <- [eitherDecode (BSL8.pack l) :: Either String Value] ]
          sent = [ objField r "input" >>= (`objField` "code") | r <- rows ]
      code `shouldBe` ExitSuccess
      map (`objField` "status") rows `shouldBe` replicate 6 (Just (String "success"))
      sent `shouldBe` map (Just . String . T.pack)
        [ "C:\\Users\\x", "back\\slash", "tab\there", "line\nbreak", "\\u0041", "\\\\n" ]
      map (fst . resultAndPresumed) rows `shouldBe` sent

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

  describe "l4 batch: TYPICALLY defaults (W3)" $ do
    -- Before W3 every one of these rows came back "Missing required field",
    -- although #EVAL honours the section default (R1: batch must agree).
    it "S1: a row that leaves a section GIVEN out takes its default and lists it in presumed" $ do
      env <- jsonEnvelope bin ["batch", batchTySection, "--inputs", batchTyOmitted]
      objField env "status" `shouldBe` Just (String "success")
      resultAndPresumed env `shouldBe` (Just (Bool True), presumedOf ["has capacity"])

    it "S2: a value the row supplies wins, and nothing is presumed" $ do
      env <- jsonEnvelope bin ["batch", batchTySection, "--inputs", batchTySupplied]
      resultAndPresumed env `shouldBe` (Just (Bool False), presumedOf [])

    -- The positive control for `presumed`: it lists defaults the evaluation
    -- FORCED (T6), not inputs the row left out. `is adult` FALSE short-circuits
    -- `has capacity` away, so the same omission presumes nothing.
    it "lists only a default the evaluation actually read" $ do
      env <- jsonEnvelope bin ["batch", batchTySection, "--inputs", batchTyUnread]
      resultAndPresumed env `shouldBe` (Just (Bool False), presumedOf [])

    it "S3: a row that leaves a rule GIVEN out takes its default" $ do
      env <- jsonEnvelope bin ["batch", batchTyRule, "--inputs", batchTyOmitted]
      objField env "status" `shouldBe` Just (String "success")
      resultAndPresumed env `shouldBe` (Just (Bool True), presumedOf ["has capacity"])

    -- R3: a row that evaluates must also validate. Before: "invalid",
    -- "Missing required field".
    it "S3: --validate-only accepts the row that evaluates" $ do
      env <- jsonEnvelope bin ["batch", batchTyRule, "--inputs", batchTyOmitted, "--validate-only"]
      objField env "status" `shouldBe` Just (String "valid")

    it "S4: YAML with the field left out gives the same row as JSON" $ do
      env <- jsonEnvelope bin ["batch", batchTyRule, "--inputs", batchTyYaml]
      resultAndPresumed env `shouldBe` (Just (Bool True), presumedOf ["has capacity"])

    it "S4: CSV with the column left out gives the same row as JSON, section and rule alike" $ do
      envS <- jsonEnvelope bin ["batch", batchTySection, "--inputs", batchTyNoCol]
      resultAndPresumed envS `shouldBe` (Just (Bool True), presumedOf ["has capacity"])
      envR <- jsonEnvelope bin ["batch", batchTyRule, "--inputs", batchTyNoCol]
      resultAndPresumed envR `shouldBe` (Just (Bool True), presumedOf ["has capacity"])

    -- T3c: an empty cell is a left-out input, not null, so one file can let
    -- one row take the default while the next supplies a value.
    it "S5: an empty CSV cell takes the default while presumption is soft" $ do
      Output code sout _ <- runL4 bin ["batch", batchTySection, "--inputs", batchTyEmpty, "--format", "json"]
      code `shouldBe` ExitSuccess
      rows <- decodeArray sout
      map resultAndPresumed rows `shouldBe`
        [ (Just (Bool True), presumedOf ["has capacity"])
        , (Just (Bool False), presumedOf [])
        ]

    -- R5: a refusal stays loud, and names the input; it must not come back as
    -- a quiet FALSE, which is the defect W1 fixed.
    it "S5: with --presumption hard the same empty cell is an error naming the input" $ do
      Output code sout _ <-
        runL4 bin [ "batch", batchTySection, "--inputs", batchTyEmpty
                  , "--presumption", "hard", "--format", "json", "--continue-on-error" ]
      code `shouldSatisfy` (/= ExitSuccess)
      rows <- decodeArray sout
      map (`objField` "status") rows `shouldBe` [Just (String "error"), Just (String "success")]
      sout `shouldSatisfy` ("Missing required field 'has capacity'" `isInfixOf`)
      sout `shouldSatisfy` ("presumption is hard" `isInfixOf`)

    it "with --presumption hard --validate-only reports the left-out input" $ do
      env <- jsonEnvelope bin [ "batch", batchTyRule, "--inputs", batchTyOmitted
                              , "--validate-only", "--presumption", "hard" ]
      objField env "status" `shouldBe` Just (String "invalid")
      objField env "errors" `shouldBe` Just (Array (pure (String "Missing required field: 'has capacity'")))

    it "S6: null never takes the default, and the error names the field (T3)" $ do
      Output code sout _ <- runL4 bin ["batch", batchTySection, "--inputs", batchTyNull]
      code `shouldSatisfy` (/= ExitSuccess)
      sout `shouldSatisfy` ("\"status\":\"error\"" `isInfixOf`)
      sout `shouldSatisfy` ("Field 'has capacity' is null" `isInfixOf`)
      Output _ vout _ <- runL4 bin ["batch", batchTySection, "--inputs", batchTyNull, "--validate-only"]
      vout `shouldSatisfy` ("\"status\":\"invalid\"" `isInfixOf`)

    -- Card O4 and the TYPICALLY page (documentation review, round 1, C10): under
    -- hard, leaving an input out is refused too, so the refusal of a null must
    -- not offer that as the way out. Under soft it still does.
    it "S6b: a null for a defaulted input offers to leave it out under soft, and does not under hard" $ do
      Output _ soft _ <- runL4 bin ["batch", batchTySection, "--inputs", batchTyNull]
      soft `shouldSatisfy` ("never takes the TYPICALLY default: supply a value, or leave it out to use the default" `isInfixOf`)
      Output _ hard _ <- runL4 bin ["batch", batchTySection, "--inputs", batchTyNull, "--presumption", "hard"]
      hard `shouldSatisfy` ("Field 'has capacity' is null, which means the value is not known, and that never takes the TYPICALLY default: supply a value" `isInfixOf`)
      hard `shouldSatisfy` (not . ("leave it out to use the default" `isInfixOf`))

    -- The cell is the same list as compact JSON, because a name may hold the
    -- characters a separator would need (`of sound mind; sober`).
    it "S7: --format csv carries a presumed column, as a JSON list" $ do
      Output code sout _ <- runL4 bin ["batch", batchTySection, "--inputs", batchTyOmitted, "--format", "csv"]
      code `shouldBe` ExitSuccess
      -- cassava ends each record with CRLF
      case map (filter (/= '\r')) (lines sout) of
        header : row : _ -> do
          header `shouldBe` "input_is adult,output,status,presumed,diagnostics"
          row `shouldSatisfy` (",success,\"[\"\"has capacity\"\"]\"," `isInfixOf`)
        other -> expectationFailure ("expected a header and a row, got: " ++ show other)
      Output _ tout _ <- runL4 bin ["batch", batchTyTwo, "--inputs", batchTyOmitted, "--format", "csv"]
      tout `shouldSatisfy` ("\"[\"\"has capacity\"\",\"\"of sound mind; sober\"\"]\"" `isInfixOf`)

    -- T3c: a quoted "" is a row whose one cell is empty, so absent; cassava's
    -- own decoder drops it as if it were a blank line (two rows in, one out,
    -- exit 0). A quoted "   " is a row too, its cell of spaces empty. A blank
    -- line is not a row, and neither is an unquoted line of spaces, in a
    -- one-column file too (review M4; ruled by Meng on 2026-10-13,
    -- legalese/l4-ide#653): the fixture's `   ` line is skipped, and to give an
    -- empty value in a one-column file, write `""`.
    it "evaluates a one-column CSV row whose only cell is \"\"" $ do
      Output code sout _ <- runL4 bin ["batch", batchTyOneCol, "--inputs", batchTyOneColCsv, "--format", "json"]
      code `shouldBe` ExitSuccess
      rows <- decodeArray sout
      map resultAndPresumed rows `shouldBe`
        [ (Just (Bool True), presumedOf ["has capacity"])
        , (Just (Bool False), presumedOf [])
        , (Just (Bool True), presumedOf ["has capacity"])
        ]

    -- Review M4 (ruled by Meng on 2026-10-13, legalese/l4-ide#653): a short
    -- row used to take the defaults of its missing cells, and a long one lost
    -- its extra cells, both with status success. A line of a tab and a space
    -- is blank, so it is skipped and still counted.
    it "refuses a CSV record whose cell count is not the header's, naming its line" $ do
      Output code sout _ <- runL4 bin ["batch", batchTySection, "--inputs", batchTyRaggedCsv, "--format", "json", "--continue-on-error"]
      code `shouldSatisfy` (/= ExitSuccess)
      rows <- decodeArray sout
      map (`objField` "status") rows `shouldBe` [Just (String "success"), Just (String "error"), Just (String "error")]
      sout `shouldSatisfy` ("Line 3 has 1 cell, but the header has 2" `isInfixOf`)
      sout `shouldSatisfy` ("Line 5 has 3 cells, but the header has 2" `isInfixOf`)
      Output _ vout _ <- runL4 bin ["batch", batchTySection, "--inputs", batchTyRaggedCsv, "--validate-only", "--continue-on-error"]
      vout `shouldSatisfy` ("Line 3 has 1 cell" `isInfixOf`)

    -- Review M1 (decided overnight 2026-10-02, pending Meng's review): where
    -- an input left out takes its default, a key that matches no input is
    -- refused, naming it and the nearest input, in a CSV header, a JSON row
    -- and a nested record, and --validate-only agrees. Where nothing took a
    -- default, an unknown key is still ignored (row 2 of the JSON fixture).
    it "refuses an unknown key where a default is filled, and ignores it elsewhere" $ do
      Output code sout _ <- runL4 bin ["batch", batchTySection, "--inputs", batchTyTypoCsv]
      code `shouldSatisfy` (/= ExitSuccess)
      sout `shouldSatisfy` ("Unknown field 'has capasity' (did you mean 'has capacity'?)" `isInfixOf`)
      Output _ jout _ <- runL4 bin ["batch", batchTySection, "--inputs", batchTyTypoJson, "--format", "json", "--continue-on-error"]
      jrows <- decodeArray jout
      map (`objField` "status") jrows `shouldBe` [Just (String "error"), Just (String "success"), Just (String "success")]
      map resultAndPresumed (drop 1 jrows) `shouldBe` [ (Just (Bool False), presumedOf []), (Just (Bool True), presumedOf ["has capacity"]) ]
      Output _ vout _ <- runL4 bin ["batch", batchTySection, "--inputs", batchTyTypoJson, "--validate-only", "--format", "json", "--continue-on-error"]
      vrows <- decodeArray vout
      map (`objField` "status") vrows `shouldBe` [Just (String "invalid"), Just (String "valid"), Just (String "valid")]
      Output _ rout _ <- runL4 bin ["batch", batchTyRecord, "--inputs", batchTyRecordTypoJson, "--format", "json", "--continue-on-error"]
      rrows <- decodeArray rout
      map (`objField` "status") rrows `shouldBe` [Just (String "error"), Just (String "success")]
      rout `shouldSatisfy` ("Unknown field 'cfg.timout' (did you mean 'cfg.timeout'?)" `isInfixOf`)
      Output _ rvout _ <- runL4 bin ["batch", batchTyRecord, "--inputs", batchTyRecordTypoJson, "--validate-only", "--format", "json", "--continue-on-error"]
      rvrows <- decodeArray rvout
      map (`objField` "status") rvrows `shouldBe` [Just (String "invalid"), Just (String "valid")]

    -- Review M2 (decided overnight 2026-10-02, pending Meng's review): {} on a
    -- record input is null too, so it is refused by name; it used to be a
    -- record that supplied nothing in batch and null on the service.
    it "reads {} on a record input as null, and refuses it by name" $ do
      Output _ sout _ <- runL4 bin ["batch", batchTyRecord, "--inputs", batchTyRecordEmptyJson, "--format", "json", "--continue-on-error"]
      rows <- decodeArray sout
      map (`objField` "status") rows `shouldBe` [Just (String "error"), Just (String "success")]
      sout `shouldSatisfy` ("Field 'cfg' is {}, which means the value is not known: supply a value" `isInfixOf`)

    it "takes every default for a JSON row {} that supplies nothing" $ do
      env <- jsonEnvelope bin ["batch", batchTyOneCol, "--inputs", batchTyEmptyRow]
      resultAndPresumed env `shouldBe` (Just (Bool True), presumedOf ["has capacity"])

    it "reads {} as a value like null: it never takes the default" $ do
      Output code sout _ <- runL4 bin ["batch", batchTySection, "--inputs", batchTyUncertain]
      code `shouldSatisfy` (/= ExitSuccess)
      sout `shouldSatisfy` ("Field 'has capacity' is {}, which means the value is not known" `isInfixOf`)

    -- Review B1: Excel's "CSV UTF-8" export starts with a byte-order mark,
    -- which used to rename the first column, so its input took its default.
    -- The first column here has one: `has capacity` FALSE must win.
    it "reads a CSV that starts with a UTF-8 byte-order mark" $ do
      env <- jsonEnvelope bin ["batch", batchTySection, "--inputs", batchTyBomCsv]
      resultAndPresumed env `shouldBe` (Just (Bool False), presumedOf [])

    it "reads CRLF line ends, and a quoted cell holding a newline, as one row each" $ do
      Output code sout _ <- runL4 bin ["batch", batchTySection, "--inputs", batchTyCrlfCsv, "--format", "json"]
      code `shouldBe` ExitSuccess
      rows <- decodeArray sout
      map resultAndPresumed rows `shouldBe`
        [ (Just (Bool True), presumedOf ["has capacity"]), (Just (Bool False), presumedOf []) ]
      Output scode sstr _ <- runL4 bin ["batch", batchTyString, "--inputs", batchTyStringCsv, "--format", "json"]
      scode `shouldBe` ExitSuccess
      srows <- decodeArray sstr
      map resultAndPresumed srows `shouldBe`
        [ (Just (Number 2), presumedOf ["n"]), (Just (Number 7), presumedOf []) ]
      sstr `shouldSatisfy` ("\"note\":\"line one\\nline two\"" `isInfixOf`)

    -- Review M3 / code #1, T4b: the switch reaches the request's decode only.
    -- A decode the rule makes of its own fills its default in both modes, and
    -- in both the answer says it rests on it, because no row could supply it
    -- (O1 condition 3, DECODERRING, ruled 2026-10-11).
    it "lets a rule's own JSONDECODE fill its defaults in both modes, and lists it in both" $ do
      soft <- jsonEnvelope bin ["batch", batchTyOwnDecode, "--inputs", batchTyOwnDecodeJson]
      resultAndPresumed soft `shouldBe` (Just (Bool True), presumedOf ["JSONDECODE Settings: limit"])
      hard <- jsonEnvelope bin ["batch", batchTyOwnDecode, "--inputs", batchTyOwnDecodeJson, "--presumption", "hard"]
      resultAndPresumed hard `shouldBe` (Just (Bool True), presumedOf ["JSONDECODE Settings: limit"])

    -- T3: null on an enum with no default used to decode to NOTHING and
    -- answer FALSE, status success. A synonym for MAYBE is a MAYBE.
    it "refuses null on an enum by name, and reads a MAYBE synonym as a MAYBE" $ do
      Output _ sout _ <- runL4 bin ["batch", batchTyEnum, "--inputs", batchTyEnumJson, "--format", "json", "--continue-on-error"]
      rows <- decodeArray sout
      map (`objField` "status") rows `shouldBe` [Just (String "error"), Just (String "success"), Just (String "success")]
      sout `shouldSatisfy` ("Field 'shade' is null, which means the value is not known" `isInfixOf`)
      map resultAndPresumed (drop 1 rows) `shouldBe`
        [ (Just (Bool True), presumedOf []), (Just (Bool True), presumedOf ["second"]) ]

    -- Review m1: batch re-prints its module, and printed literals and the
    -- record's TYPICALLY went through a Double. #EVAL says TRUE.
    it "keeps a decimal default exact through the re-print" $ do
      Output code sout _ <- runL4 bin ["batch", batchTyExact, "--inputs", batchTyExactJson, "--format", "json"]
      code `shouldBe` ExitSuccess
      rows <- decodeArray sout
      map resultAndPresumed rows `shouldBe`
        [ (Just (Bool True), presumedOf ["r"]), (Just (Bool True), presumedOf []), (Just (Bool False), presumedOf []) ]

    -- With presumption hard every defaulted input left out is named in one
    -- run, as --validate-only names them, and as one with no default is.
    -- Hard refuses a left-out defaulted input before anything runs, even one
    -- the rule would not have read: the same eager refusal as for an input
    -- with no default. The batch page says so.
    it "with --presumption hard refuses a left-out default the rule would not read" $ do
      Output code sout _ <- runL4 bin ["batch", batchTySection, "--inputs", batchTyUnread, "--presumption", "hard"]
      code `shouldSatisfy` (/= ExitSuccess)
      sout `shouldSatisfy` ("Missing required field 'has capacity'" `isInfixOf`)

    it "with --presumption hard names every defaulted input left out" $ do
      Output code sout _ <- runL4 bin ["batch", batchTyTwo, "--inputs", batchTyOmitted, "--presumption", "hard"]
      code `shouldSatisfy` (/= ExitSuccess)
      sout `shouldSatisfy` ("Missing required fields 'of sound mind; sober'" `isInfixOf`)
      sout `shouldSatisfy` ("'has capacity' (it has a TYPICALLY default" `isInfixOf`)

    -- T1b: the decoder fills a record field from its DECLARE, and an enum
    -- default resolves on a field (p10, which used to fail to check) as it
    -- does on a GIVEN. `presumed` names a field by its path, in force order.
    it "fills record-field and enum defaults, and presumes only what was read" $ do
      Output code sout _ <- runL4 bin ["batch", batchTyRecord, "--inputs", batchTyRecordJson, "--format", "json"]
      code `shouldBe` ExitSuccess
      rows <- decodeArray sout
      map resultAndPresumed rows `shouldBe`
        [ (Just (Number 32), presumedOf ["cfg.colour", "shade", "cfg.timeout"])
        , (Just (Number 0), presumedOf [])
        , (Just (Number 0), presumedOf ["cfg.colour"])
        ]

    -- The decoder knows the field defaults of an IMPORTed module's records too
    -- (the evaluator is handed the importer's transitive imports).
    it "fills a field default declared in an imported module" $ do
      env <- jsonEnvelope bin ["batch", batchTyImported, "--inputs", batchTyImportedJson]
      resultAndPresumed env `shouldBe` (Just (Number 32), presumedOf ["cfg.timeout"])

    -- T3c's MAYBE paragraph: a left-out MAYBE input with no default is
    -- NOTHING while soft, missing while hard. The fixture's MAYBE comes first,
    -- which also pins the wrapper's InputArgs layout: a leading ", " after a
    -- MAYBE field used to fail every row with "incorrect indentation".
    it "an empty cell for a MAYBE input is NOTHING when soft and missing when hard" $ do
      Output code sout _ <- runL4 bin ["batch", batchTyMaybe, "--inputs", batchTyMaybeCsv, "--format", "json"]
      code `shouldBe` ExitSuccess
      rows <- decodeArray sout
      -- NOTHING for a left-out MAYBE is a presumption (T1b puts it under the
      -- switch), so it is listed like a default.
      map resultAndPresumed rows `shouldBe`
        [ (Just (Number 0), presumedOf ["premium"]), (Just (Number 7), presumedOf []) ]
      Output hcode hout _ <-
        runL4 bin [ "batch", batchTyMaybe, "--inputs", batchTyMaybeCsv
                  , "--presumption", "hard", "--format", "json", "--continue-on-error" ]
      hcode `shouldSatisfy` (/= ExitSuccess)
      hrows <- decodeArray hout
      map (`objField` "status") hrows `shouldBe` [Just (String "error"), Just (String "success")]
      hout `shouldSatisfy` ("Missing required field 'premium'" `isInfixOf`)

  -- W4 and W5: a rule's own defaulted input, and a record's defaulted field,
  -- may be left out at a NAMED site. The default is taken inside the rules, so
  -- no request could have supplied it: presumption does not withdraw it, soft or
  -- hard. The answer rests on it in both modes and lists it under the
  -- application that took it (T4b, R8; O1, ruled 2026-10-11).
  describe "l4 batch: TYPICALLY at a named site (W4, W5)" $ do
    -- Before: the module did not check ("you have not supplied these inputs:
    -- rate", and `timeout`), so there was no row to run. The request's own
    -- `rate` is 7 and is NOT what `scaled` takes: it takes its default 3.
    it "takes the default under soft, and lists it under the application: the answer rests on it" $ do
      Output code sout _ <- runL4 bin ["batch", batchTyNamed, "--inputs", batchTyNamedJson, "--format", "json"]
      code `shouldBe` ExitSuccess
      rows <- decodeArray sout
      map resultAndPresumed rows `shouldBe`
        [ (Just (Number 60), presumedOf ["WITH scaled: rate", "WITH Config: timeout"])
        , (Just (Number 0), presumedOf [])
        ]

    -- The positive control is the second row: `use` FALSE never reaches either
    -- site, so nothing is listed. The report counts what the answer rests on.
    it "takes the same defaults with --presumption hard, and lists them under the application" $ do
      Output code sout _ <-
        runL4 bin [ "batch", batchTyNamed, "--inputs", batchTyNamedJson
                  , "--presumption", "hard", "--format", "json" ]
      code `shouldBe` ExitSuccess
      rows <- decodeArray sout
      map resultAndPresumed rows `shouldBe`
        [ (Just (Number 60), presumedOf ["WITH scaled: rate", "WITH Config: timeout"])
        , (Just (Number 0), presumedOf [])
        ]

  -- T1, ARCHAISM, ruled 2026-10-09: `T WITHAL` is the record with EVERY field's
  -- default and nothing written. It is the record that a rule's own JSONDECODE
  -- of "{}" gives, and it is a default taken inside the rules, so it is listed
  -- as `WITH T: field` in both modes exactly as a WITH that leaves the field
  -- out is (above), beside the decode's own `JSONDECODE T: field` (O1
  -- and DECODERRING, ruled 2026-10-11). `{}` as the VALUE of a
  -- record input is still `null` and is refused (M2); WITHAL is the spelling
  -- for it inside the rules.
  describe "l4 batch: T WITHAL (T1)" $ do
    -- What `same defaults` lists: the decode's defaults, then WITHAL's.
    let withalSameDefaults =
          [ "JSONDECODE Settings: limit", "WITH Settings: limit"
          , "JSONDECODE Settings: strict", "WITH Settings: strict" ]
    it "builds the record a decode of {} gives, and takes and lists the defaults in both modes" $ do
      -- the second row is the positive control: the answer depends on the default
      Output code sout _ <-
        runL4 bin [ "batch", batchWithal, "--inputs", batchWithalJson
                  , "--entrypoint", "within limit", "--format", "json" ]
      code `shouldBe` ExitSuccess
      rows <- decodeArray sout
      map resultAndPresumed rows `shouldBe`
        [ (Just (Bool True), presumedOf ["WITH Settings: limit"])
        , (Just (Bool False), presumedOf ["WITH Settings: limit"])
        ]
      Output scode ssout _ <-
        runL4 bin [ "batch", batchWithal, "--inputs", batchWithalJson, "--format", "json" ]
      scode `shouldBe` ExitSuccess
      srows <- decodeArray ssout
      map resultAndPresumed srows `shouldBe`
        [ (Just (Bool True), presumedOf withalSameDefaults)
        , (Just (Bool True), presumedOf withalSameDefaults)
        ]

    it "lists the same entries with --presumption hard, as WITH T: field beside the decode's own" $ do
      Output code sout _ <-
        runL4 bin [ "batch", batchWithal, "--inputs", batchWithalJson
                  , "--entrypoint", "within limit", "--presumption", "hard", "--format", "json" ]
      code `shouldBe` ExitSuccess
      rows <- decodeArray sout
      map resultAndPresumed rows `shouldBe`
        [ (Just (Bool True), presumedOf ["WITH Settings: limit"])
        , (Just (Bool False), presumedOf ["WITH Settings: limit"])
        ]
      Output scode ssout _ <-
        runL4 bin [ "batch", batchWithal, "--inputs", batchWithalJson
                  , "--presumption", "hard", "--format", "json" ]
      scode `shouldBe` ExitSuccess
      srows <- decodeArray ssout
      map resultAndPresumed (take 1 srows) `shouldBe`
        [ ( Just (Bool True)
          , presumedOf withalSameDefaults ) ]

  describe "l4 check: T WITHAL (T1)" $ do
    it "names the field with no default, on a record from an IMPORT" $ do
      Output code _ serr <- runL4 bin ["check", withalImportMissing]
      code `shouldSatisfy` (/= ExitSuccess)
      serr `shouldSatisfy` ("WITHAL takes the default of every field" `isInfixOf`)
      serr `shouldSatisfy` ("item of type STRING" `isInfixOf`)
      -- the deprecation warnings name each field that has a default, `quantity`
      -- among them, so they are left out of what must not name it
      withoutDeprecationWarnings serr `shouldSatisfy` (not . ("quantity" `isInfixOf`))

    it "is only the ordinary 'could not find a definition' on the name of a type" $ do
      Output code _ serr <- runL4 bin ["check", withalTypeName]
      code `shouldSatisfy` (/= ExitSuccess)
      serr `shouldSatisfy` ("I could not find a definition for the identifier" `isInfixOf`)
      serr `shouldSatisfy` (not . ("WITHAL builds a record" `isInfixOf`))

  -- Review F1, 2026-10-03: a default whose value is a bare constructor was
  -- listed whenever the same constructor was evaluated anywhere later in the
  -- run, and two such defaults shared one registry slot. Each case below is a
  -- default that is NOT read, or a pair of which only one is, with a later use
  -- of the same constructor to trip it. The numeric defaults above never could.
  describe "l4 batch: a constructor default at a named site is listed only if the answer read it" $ do
    -- Under hard; soft lists the same entries for these sites (the first test
    -- of the describe above), so a wrong listing shows in either mode.
    let rowsFor entry = do
          Output code sout _ <-
            runL4 bin [ "batch", batchTyCtors, "--inputs", batchTyCtorsJson
                      , "--entrypoint", entry, "--presumption", "hard", "--format", "json" ]
          code `shouldBe` ExitSuccess
          map resultAndPresumed <$> decodeArray sout

    it "lists nothing while an AND stops before the default, and the default once it is read" $ do
      rows <- rowsFor "short circuits"
      rows `shouldBe`
        [ (Just (Number 0), presumedOf [])
        , (Just (Number 0), presumedOf ["WITH both: b"])
        ]

    it "lists nothing for an enum default the rule never mentions, though the rule evaluates that constructor" $ do
      rows <- rowsFor "never mentioned"
      rows `shouldBe`
        [ (Just (String "Red"), presumedOf [])
        , (Just (String "Red"), presumedOf [])
        ]

    it "lists the one of two defaults of the same constructor that was read, and not the other" $ do
      rows <- rowsFor "two of one constructor"
      rows `shouldBe`
        [ (Just (Bool False), presumedOf ["WITH readsB: b"])
        , (Just (Bool False), presumedOf ["WITH readsB: b"])
        ]

    it "lists nothing for a record's boolean field that the construction left out and nothing read" $ do
      rows <- rowsFor "unread field"
      rows `shouldBe`
        [ (Just (Bool True), presumedOf [])
        , (Just (Bool True), presumedOf [])
        ]

  -- Review m1, 2026-10-03: the entry named the rule by whatever the callee's
  -- resolved name carried, so an AKA alias, the section a rule is declared in
  -- and a mixfix rule's canonical pattern all leaked into it. Card O6
  -- (ruled 2026-10-11): the name is the declaration's own, behind the headings
  -- it is declared under, whatever the site called it.
  describe "l4 batch: a default taken at a named site is listed under the declaration's own name" $ do
    it "names the rule and the record behind their section: not an alias, not a mixfix pattern" $ do
      Output code sout _ <-
        runL4 bin [ "batch", batchTyLabels, "--inputs", batchTyLabelsJson
                  , "--presumption", "hard", "--format", "json" ]
      code `shouldBe` ExitSuccess
      rows <- decodeArray sout
      map resultAndPresumed rows `shouldBe`
        [ ( Just (Number 140)
          , presumedOf ["WITH Pricing.scaled: rate", "WITH Pricing.`scaled by`: factor", "WITH Pricing.Config: timeout"] )
        ]

  -- Card O6, ruled 2026-10-11. Before, the entry named a rule by its bare
  -- name, so two rules of one name in different sections gave one entry for
  -- three answers (30, 50, 80): the row that rests on two defaults listed one.
  -- Naming the section tells them apart. It cannot for a rule at the top of a
  -- file, which has no heading, or for a local of a WHERE: the last two tests
  -- pin that these still give one entry, so the pages that state the limit
  -- stay true.
  describe "l4 batch: two declarations of one name in different sections give two entries" $ do
    let rowsOf file json = do
          Output code sout _ <- runL4 bin ["batch", file, "--inputs", json, "--format", "json"]
          code `shouldBe` ExitSuccess
          map resultAndPresumed <$> decodeArray sout

    it "tells apart two rules of one name in sibling sections" $ do
      rows <- rowsOf batchTyCollideSections batchTyCollideJson
      rows `shouldBe`
        [ (Just (Number 30), presumedOf ["WITH Alpha.scaled: rate"])
        , (Just (Number 50), presumedOf ["WITH Beta.scaled: rate"])
        , (Just (Number 80), presumedOf ["WITH Alpha.scaled: rate", "WITH Beta.scaled: rate"])
        ]

    it "tells apart two records of one name in sibling sections" $ do
      rows <- rowsOf batchTyCollideRecords batchTyCollideJson
      rows `shouldBe`
        [ (Just (Number 30), presumedOf ["WITH Alpha.Config: timeout"])
        , (Just (Number 60), presumedOf ["WITH Beta.Config: timeout"])
        , (Just (Number 90), presumedOf ["WITH Alpha.Config: timeout", "WITH Beta.Config: timeout"])
        ]

    it "still gives one entry for top-level rules of one name in two imported files" $ do
      rows <- rowsOf batchTyCollideImport batchTyCollideRowsJson
      rows `shouldBe`
        [ (Just (Number 30), presumedOf ["WITH scaled: rate"])
        , (Just (Number 50), presumedOf ["WITH scaled: rate"])
        , (Just (Number 80), presumedOf ["WITH scaled: rate"])
        ]

    -- Assumed, not ruled: a part of a qualified name that is more than one
    -- plain word, or holds a dot, is written in backticks as L4 writes a
    -- qualified name in source and in its errors. Without it `Part 1. Fees.scaled`
    -- cannot be split back into a heading and a rule.
    it "writes a heading with a space or a dot in backticks, as L4 does" $ do
      rows <- rowsOf batchTyCollideSpaced batchTyCollideJson
      rows `shouldBe`
        [ (Just (Number 30), presumedOf ["WITH `Part 1. Fees`.scaled: rate"])
        , (Just (Number 50), presumedOf ["WITH `Part 2`.scaled: rate"])
        , (Just (Number 80), presumedOf ["WITH `Part 1. Fees`.scaled: rate", "WITH `Part 2`.scaled: rate"])
        ]

    -- Found in review of the quoting commit: an owner with no section in front
    -- of it was never quoted, so a top-level rule called `Pricing.scaled` and
    -- the rule `scaled` under `§ Pricing` both printed `Pricing.scaled`. The
    -- rows answer 30 (the top-level rule, default 3), 50 (the sectioned one,
    -- default 5) and 80 (both).
    it "does not print a top-level rule called `Pricing.scaled` as the rule `scaled` under a section" $ do
      rows <- rowsOf batchTyCollideDotted batchTyCollideRowsJson
      rows `shouldBe`
        [ (Just (Number 30), presumedOf ["WITH `Pricing.scaled`: rate"])
        , (Just (Number 50), presumedOf ["WITH Pricing.scaled: rate"])
        , (Just (Number 80), presumedOf ["WITH `Pricing.scaled`: rate", "WITH Pricing.scaled: rate"])
        ]

    it "writes a top-level name that needs backticks in backticks, as it does under a section" $ do
      rows <- rowsOf batchTyCollideTopmix batchTyCollideTopmixJson
      rows `shouldBe`
        [ (Just (Number 50), presumedOf ["WITH `scaled by`: factor", "WITH `two words`: the rate"]) ]

    -- Found in review. The entry names the sections, not the file, so the same
    -- name under the same sections in two imported files is one entry.
    it "still gives one entry for the same name under the same section in two imported files" $ do
      rows <- rowsOf batchTyCollideSecImport batchTyCollideRowsJson
      rows `shouldBe`
        [ (Just (Number 30), presumedOf ["WITH Pricing.scaled: rate"])
        , (Just (Number 50), presumedOf ["WITH Pricing.scaled: rate"])
        , (Just (Number 80), presumedOf ["WITH Pricing.scaled: rate"])
        ]

    -- Found in review. A WHERE local is named bare, so it shares an entry with a
    -- top-level rule of that name.
    it "still gives one entry for a WHERE local and a top-level rule of one name" $ do
      rows <- rowsOf batchTyCollideWhereTop batchTyCollideRowsJson
      rows `shouldBe`
        [ (Just (Number 30), presumedOf ["WITH scaled: rate"])
        , (Just (Number 50), presumedOf ["WITH scaled: rate"])
        , (Just (Number 80), presumedOf ["WITH scaled: rate"])
        ]

    it "still gives one entry for two WHERE locals of one name" $ do
      rows <- rowsOf batchTyCollideWhere batchTyCollideRowsJson
      rows `shouldBe`
        [ (Just (Number 30), presumedOf ["WITH scaled: rate"])
        , (Just (Number 50), presumedOf ["WITH scaled: rate"])
        , (Just (Number 80), presumedOf ["WITH scaled: rate"])
        ]

  -- Assumed, not ruled (following card O6): a decode the rules make names the record as it is
  -- DECLARED, behind the heading it is declared under and quoted as the WITH
  -- entry of the same record is, whichever way the decode site spelled the type.
  -- Before, it named the type as the site spelled it: the same record decoded
  -- twice was two entries, two different records of one name were one, and the
  -- decode entry lacked the heading the WITH entry beside it carried. Both modes
  -- list the same entries (the switch does not reach a decode the rules make).
  describe "l4 batch: a JSONDECODE entry names the record as it is declared" $ do
    let entriesFor file ep extra = do
          Output code sout _ <-
            runL4 bin ([ "batch", file, "--inputs", batchTyDecodeJson
                       , "--entrypoint", ep, "--format", "json" ] <> extra)
          code `shouldBe` ExitSuccess
          map resultAndPresumed <$> decodeArray sout
        inBothModes file ep expected = do
          soft <- entriesFor file ep []
          hard <- entriesFor file ep ["--presumption", "hard"]
          soft `shouldBe` expected
          hard `shouldBe` expected

    it "names one record once, however the decode site spelled its type" $
      inBothModes batchTyDecodeSpelling "go"
        [ ( Just (Number 40)
          , presumedOf ["JSONDECODE Pricing.Settings: limit", "WITH Pricing.Settings: limit"] ) ]

    it "tells two records of one name apart, as the WITH entries do" $
      inBothModes batchTyDecodeTwoSections "both"
        [ ( Just (Number 218)
          , presumedOf [ "JSONDECODE Alpha.Settings: limit", "JSONDECODE Beta.Settings: limit"
                       , "WITH Alpha.Settings: limit", "WITH Beta.Settings: limit" ] ) ]

    it "writes a heading that needs backticks in backticks, as the WITH entry does" $
      inBothModes batchTyDecodeHeading "same defaults"
        [ ( Just (Bool True)
          , presumedOf [ "JSONDECODE `Part 1. Fees`.Settings: limit", "WITH `Part 1. Fees`.Settings: limit"
                       , "JSONDECODE `Part 1. Fees`.Settings: strict", "WITH `Part 1. Fees`.Settings: strict" ] ) ]

    -- a bare MAYBE field the decoder fills with NOTHING is listed too, in both modes
    it "lists a MAYBE field a decode filled with NOTHING, behind the heading, in both modes" $
      inBothModes batchTyDecodeHeading "partial decode"
        [ ( Just (Bool True)
          , presumedOf ["JSONDECODE `Part 1. Fees`.Partial: cap", "JSONDECODE `Part 1. Fees`.Partial: note"] ) ]

    -- KNOWN LIMIT. The headings of an imported module do not reach the
    -- evaluator, so a record declared under a heading in an IMPORTED module is
    -- named bare by a decode, where the WITH entry beside it carries the
    -- heading. If the headings are ever carried across, this test and the pages
    -- that state the limit change together.
    it "still names an imported record bare, where the WITH entry carries its heading" $
      inBothModes batchTyDecodeImport "coats"
        [ ( Just (Number 9)
          , presumedOf ["WITH `Stock items`.`Paint Order`: coats", "JSONDECODE `Paint Order`: coats"] ) ]

  -- Decision O3. A named site whose callee has an overload takes a default only
  -- when no other rule of that name could take the inputs the site writes. Here
  -- the other `scaled` wants a STRING for `base` and the request gives a number,
  -- so the site means the first `scaled` and it takes its default for `rate`.
  -- Only the answer is pinned under soft: what soft lists in `presumed` for a
  -- default taken inside the rules is a separate question (decision O1).
  describe "l4 batch: a named site that the written inputs settle between overloads takes the default" $ do
    it "answers under soft" $ do
      Output code sout _ <-
        runL4 bin [ "batch", batchTyOverload, "--inputs", batchTyOverloadJson, "--format", "json" ]
      code `shouldBe` ExitSuccess
      rows <- decodeArray sout
      map (fst . resultAndPresumed) rows `shouldBe` [Just (Number 30)]

    it "answers under hard, and lists the default under the rule's own name" $ do
      Output code sout _ <-
        runL4 bin [ "batch", batchTyOverload, "--inputs", batchTyOverloadJson
                  , "--presumption", "hard", "--format", "json" ]
      code `shouldBe` ExitSuccess
      rows <- decodeArray sout
      map resultAndPresumed rows `shouldBe`
        [ (Just (Number 30), presumedOf ["WITH scaled: rate"]) ]

  -- `presumed` lists the defaults THIS ROW's evaluation took. A file that keeps a
  -- @#TRACE@ evaluates it once per row, and the default its event's party takes
  -- (`licence`, left out of `Driver WITH name IS "Alice"`) used to be listed in
  -- every row, in both modes, though the row had supplied `licence` itself.
  describe "l4 batch: presumed does not list a default the file's own directive took" $ do
    let batchWith entry presumption input =
          jsonEnvelope bin [ "batch", batchTyDirective, "--inputs", input, "--entrypoint", entry
                           , "--presumption", presumption ]
    -- The contract rule the directive runs is not an export: since DEON (B,
    -- 2026-12-04) a contract rule cannot be deployed, and l4 batch refuses one.
    it "a row that supplies the field lists nothing, under soft and under hard" $ do
      envS <- batchWith "licence of" "soft" batchTyDirectiveSupplied
      envH <- batchWith "licence of" "hard" batchTyDirectiveSupplied
      objField envS "presumed" `shouldBe` presumedOf []
      objField envH "presumed" `shouldBe` presumedOf []

    -- the positive control: the row's own evaluation does take the default
    it "still lists the row's own default, and only that one" $ do
      envSupplied <- batchWith "licence of" "soft" batchTyDirectiveSupplied
      envOmitted  <- batchWith "licence of" "soft" batchTyDirectiveOmitted
      -- the file's #TRACE has a result of its own, ahead of the row's
      let rowResult env = case objField env "output" of
            Just (Array rs) | not (null rs) -> objField (last (toList rs)) "result"
            _                               -> Nothing
      (rowResult envSupplied, objField envSupplied "presumed") `shouldBe` (Just (String "learner"), presumedOf [])
      (rowResult envOmitted,  objField envOmitted  "presumed") `shouldBe` (Just (String "full"),    presumedOf ["driver.licence"])

    it "under hard, a row that leaves the field out is refused and lists nothing" $ do
      env <- batchWith "licence of" "hard" batchTyDirectiveOmitted
      objField env "status" `shouldBe` Just (String "error")
      objField env "presumed" `shouldBe` presumedOf []

  -- Each example works in a directory of its own (`withSystemTempDirectory`):
  -- two runs of this suite on one machine, say two worktrees' gates at once,
  -- used to share fixed names here and delete each other's directories.
  describe "l4 trace (output path safety)" $ do
    it "never runs a shell for the output path, so metacharacters can't inject" $ withSystemTempDirectory "l4-trace-injection" \work -> do
      -- Render into a directory whose *name* would execute `touch <sentinel>`
      -- if the path were ever handed to a shell. With a direct `proc` call it
      -- is just a literal (if unusual) directory name. The sentinel must not
      -- appear regardless of whether Graphviz's `dot` is installed.
      -- The sentinel is relative, run from a scratch directory: an absolute
      -- Windows path would put a drive colon into the directory name.
      let sentinel = "l4-trace-injection-sentinel"
          evilDir  = "l4trace$(touch " ++ sentinel ++ ").d"
      createDirectoryIfMissing True (work </> evilDir)
      fixture <- makeAbsolute evalTraceFixture
      _ <- runL4In (Just work) Nothing bin
        ["trace", fixture, "--format", "png", "--output-dir", evilDir]
      ranShell <- doesFileExist (work </> sentinel)
      ranShell `shouldBe` False

    it "writes trace output into a directory whose path contains a space" $ withSystemTempDirectory "l4-trace-out" \tmp -> do
      -- The `.dot` branch needs no external tools; it exercises the same
      -- outDir path-join the png/svg branches feed to `dot`, proving spaces
      -- survive instead of being word-split.
      let outDir = tmp </> "l4 trace out"   -- note the space
      Output code _ _ <- runL4 bin ["trace", evalTraceFixture, "--format", "dot", "--output-dir", outDir]
      code `shouldBe` ExitSuccess
      wrote <- doesFileExist (outDir </> "evaltrace-eval1.dot")
      wrote `shouldBe` True

    it "runs no shell for --output-dir, and renders or fails with a diagnostic" $ withSystemTempDirectory "l4-trace-metachar" \work -> do
      -- `;` ends a shell command, so this name, handed to a shell, runs
      -- `touch PWNED` in the working directory. The marker is relative, so
      -- unlike the case above the name has no drive colon and no separator,
      -- and is a legal directory on Windows as well.
      let evilDir = "o;touch PWNED;x"
      fixture <- makeAbsolute evalTraceFixture
      Output code _ serr <- runL4In (Just work) Nothing bin
        ["trace", fixture, "--format", "png", "--output-dir", evilDir]
      ranShell <- doesFileExist (work </> "PWNED")
      rendered <- doesFileExist (work </> evilDir </> "evaltrace-eval1.png")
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
        Just _ -> withSystemTempDirectory "l4-trace-dash-path" \work -> do
          let svgFile = work </> "-out" </> "evaltrace-eval1.svg"
          fixture <- makeAbsolute evalTraceFixture
          Output code _ _ <- runL4In (Just work) Nothing bin
            ["trace", fixture, "--format", "svg", "--output-dir=-out"]
          wrote <- doesFileExist svgFile
          svg <- if wrote
            then T.unpack . TE.decodeUtf8Lenient <$> BS.readFile svgFile
            else pure ""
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

  -- Main's "l4 batch leaves out a #TRACE" is not here: `l4 batch` runs the module's #TRACE (the sync d4cf39cdc2 did not carry #1043's drop of it),
  -- so `batch-trace.l4` answers with the trace's division by zero ahead of the export's 42, as `l4 batch` did before.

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
  -- Pending: main's printer writes no annotation back; unstable's prettyLayout
  -- re-emits them, and `l4 run` prints values through it (the 2026-11 sync, D9).
  xdescribe "l4 run prints a value without its annotations" $ do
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

    -- Exit 3 is "this file is refused", with the reason on stderr and nothing
    -- written to stdout; 1 is "this file does not check" (above).
    -- A type with parameters is described since the sync of main (#779's
    -- definitions, `Box OF NUMBER`); a type no JSON value can be is still
    -- refused.
    it "jl4-schema refuses an input it cannot describe, with exit 3 and the reason" $
      withProject \dir -> do
        writeFile (dir </> "widget.l4") $ unlines
          [ "ASSUME Widget IS A TYPE"
          , ""
          , "@export default reads a widget"
          , "GIVEN x IS A Widget"
          , "GIVETH A NUMBER"
          , "f x MEANS 1"
          ]
        schema <- schemaGenerator
        Output code sout serr <- runL4 schema [dir </> "widget.l4"]
        code `shouldBe` ExitFailure 3
        serr `shouldSatisfy` ("Error: x: the type Widget has no JSON form" `isInfixOf`)
        sout `shouldNotSatisfy` ("$schema" `isInfixOf`)

    -- `l4` sets UTF-8 on its handles before anything else (jl4/app/L4/Cli/Main.hs), so
    -- that a refusal naming a `ß` or a `§` does not die in the runtime's own
    -- encoding. jl4-schema prints its refusals with hPutStrLn on stderr and reads
    -- the module with Text.readFile, so it needs the same two lines. The fixture
    -- is written as bytes and the child is run under LC_ALL=C, so that the
    -- locale of whoever runs the suite decides nothing.
    -- Not shown to guard it: on macOS this test passes with and without the two
    -- lines, because the runtime there writes UTF-8 whatever the locale says
    -- (measured 2026-12-02 under LC_ALL=C, LANG=C, LC_ALL=POSIX and a Latin-1
    -- locale). A Linux runner is where it can fail; none was available to try.
    it "jl4-schema names a type with a non-ASCII name in its refusal, under the C locale" $
      withProject \dir -> do
        BS.writeFile (dir </> "strasse.l4") $ TE.encodeUtf8 $ T.pack $ unlines
          [ "DECLARE Straße"
          , ""
          , "@export default reads a Straße"
          , "GIVEN x IS A Straße"
          , "GIVETH A NUMBER"
          , "f x MEANS 1"
          ]
        schema <- schemaGenerator
        parent <- getEnvironment
        let cLocale = ("LC_ALL", "C") : filter ((`notElem` ["LC_ALL", "LANG", "LC_CTYPE"]) . fst) parent
        Output code _ serr <- runL4WithEnv (Just cLocale) schema [dir </> "strasse.l4"]
        code `shouldBe` ExitFailure 3
        serr `shouldSatisfy` ("Error: x: the type Straße has no JSON form" `isInfixOf`)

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
        -- each.
        fileMessageFor :: T.Text -> T.Text
        fileMessageFor modules = "This file imports " <> modules <> ", so nothing is evaluated; `l4 check` on the file shows the errors."
        fileMessage = fileMessageFor "`lib`, which has errors"
        -- The REPL used to end each refusal by saying it would not see a fix
        -- until it was started again; it sees one on :reload now
        -- (legalese/l4-ide#878), so a refusal must not say that.
        noRestartAdvice :: T.Text -> Expectation
        noRestartAdvice said = said `shouldNotSatisfy` T.isInfixOf "start the REPL again"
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
        both o `shouldSatisfy` isInfixOf "The second input of PLUS is expected to be of type"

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
      both o `shouldSatisfy` isInfixOf "The imported module lib has errors (line 6: The second input of PLUS is expected to be of type)"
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

    forM_ ["lts", "explore", "prove", "coverage"] \cmd ->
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
      mapM_ noRestartAdvice (loaded : rs)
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
      let refusal name = "`:import` added `" <> name <> "`, which has errors, so nothing is evaluated; `:imports` lists what `:import` added, and `:reset` removes it."
      mapM_ noRestartAdvice rs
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
      resultIn 1 o `shouldSatisfy` T.isInfixOf "Result:\n  42\n"
      resultIn 2 o `shouldSatisfy` T.isInfixOf "assertion satisfied"

    it "still evaluates a line that reads nothing from a clean import" $ do
      o <- runL4 bin ["run", okDir </> "plain.l4"]
      o.outExit `shouldBe` ExitSuccess
      resultIn 1 o `shouldSatisfy` T.isInfixOf "Result:\n  2\n"

    it "still evaluates a file whose import only warns" $ do
      o <- runL4 bin ["run", fixtureDir </> "imports-warning" </> "eval.l4"]
      o.outExit `shouldBe` ExitSuccess
      resultIn 1 o `shouldSatisfy` T.isInfixOf "Result:\n  1\n"

    it "still traces, lists, explores, proves and covers over a clean import" $ do
      traced <- runL4 bin ["trace", okDir </> "trace.l4"]
      traced.outExit `shouldBe` ExitSuccess
      -- the traced directive's value, 42 PLUS 1, at the root of its graph
      traced.outStdout `shouldSatisfy` isInfixOf "\\n43\""
      listed <- runL4 bin ["lts", okDir </> "duty.l4"]
      listed.outExit `shouldBe` ExitSuccess
      listed.outStdout `shouldSatisfy` isInfixOf "duty — after 1 event"
      explored <- runL4 bin ["explore", okDir </> "duty.l4"]
      -- the WITHIN reads `the answer` from lib, which the explorer works out
      -- as 42 and ticks past (smucclaw/l4-ide#1107; before it, it left
      -- that tick untried, and exited 2 with 2 states and 2 transitions)
      explored.outExit `shouldBe` ExitSuccess
      explored.outStdout `shouldSatisfy` isInfixOf "3 states, 4 transitions"
      explored.outStdout `shouldSatisfy` isInfixOf "time passes the deadline 42 (WAITUNTIL 43)"
      proved <- runL4 bin ["prove", okDir </> "duty.l4"]
      proved.outExit `shouldBe` ExitSuccess
      proved.outStdout `shouldSatisfy` isInfixOf "by evaluation: assertion satisfied"
      covered <- runL4 bin ["coverage", okDir </> "duty.l4"]
      covered.outExit `shouldBe` ExitSuccess
      covered.outStdout `shouldSatisfy` isInfixOf "2 witnessed"
      mapM_ (noInternalError . both) [traced, listed, explored, proved, covered]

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

  -- Regression test for smucclaw/l4-ide#1008: every module used to be checked
  -- (and evaluated) once per import PATH, so a type error in a module reached by
  -- several paths was reported once per path (10 times under `check`, 36 under
  -- `run` on this fixture). It must be reported exactly once. Since
  -- smucclaw/l4-ide#1025, `run` does not evaluate a file whose import has
  -- errors, so the `run` arm only type-checks, as `check` does; the evaluation
  -- of a diamond is covered by jl4-lsp's ImportOnceSpec, over one with no error.
  describe "l4 diagnostics in a shared imported module" $
    for_ ["check", "run"] \cmd ->
      it ("reports a type error in a diamond's bottom module once under " <> cmd) $ do
        Output code sout serr <- runL4 bin [cmd, dupDiagDiamondEntry]
        code `shouldNotBe` ExitSuccess
        -- The error names the operator as written (Thomas's a0a01b3be), and its
        -- first line is quoted again by each importer's "has errors" note, so
        -- the count is of the error itself: its first line ends the line.
        countInfix "The second input of PLUS is expected to be of type\n" (filter (/= '\r') (sout <> serr)) `shouldBe` 1

  -- Regression test for smucclaw/l4-ide#906: a diamond import over the
  -- embedded-library fallback used to starve the second sibling of the shared
  -- bottom's environment. `main.l4` imports two embedded siblings
  -- (actus-daycount, actus-schedule) that both IMPORT the embedded `daydate`;
  -- `actus-schedule` uses `Days in month`, defined in `daydate`. Run under the
  -- embedded-only regime (no JL4_LIBRARY_PATH, empty XDG) so the whole closure
  -- is served by the LSP/Shake embedded fallback — exactly the path CI's
  -- JL4_LIBRARY_PATH normally hides. Before the fix this exited non-zero with
  -- "I could not find a definition for the identifier `Days in month`".
  describe "l4 embedded-library diamond imports (#906)" $ do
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

  -- Regression tests for LIBRARY-RESOLUTION-SHADOW-SPEC (Option B′ ordering +
  -- Option E shadow warning). All run in the dev regime: JL4_LIBRARY_PATH
  -- unset, XDG_DATA_HOME pointed at a fabricated store. The incident being
  -- guarded against (§3.1 of the spec): a machine-global XDG symlink silently
  -- shadowing the stdlib the binary was built with.
  describe "l4 library resolution shadow (B′)" $ do
    -- `tmp` is the example's own directory (`withSystemTempDirectory`), so
    -- two runs of this suite on one machine cannot share a store.
    let mkXdgStore tmp libFileName mkLib = do
          let xdgHome = tmp </> "xdg"
              store = xdgHome </> "jl4" </> "libraries"
          createDirectoryIfMissing True store
          _ <- mkLib (store </> libFileName)
          pure xdgHome
        poison = "this is not L4 at all ("

    it "embedded stdlib outranks a poisoned machine-global XDG copy" $ withSystemTempDirectory "l4-shadow" \tmp -> do
      xdgHome <- mkXdgStore tmp "prelude.l4" \p -> writeFile p poison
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
      -- the poisoned file name them too.
      serr `shouldSatisfy` ("Multiple differing copies of module `prelude`" `isInfixOf`)
      serr `shouldSatisfy` ("[chosen]   embedded stdlib" `isInfixOf`)
      serr `shouldSatisfy` ("[shadowed] XDG data dir" `isInfixOf`)

    -- The example below makes a symbolic link, and is marked pending where the
    -- account may not make one (Windows without the symlink privilege). This
    -- pins that path: a link made in a folder the account may not write to is
    -- reported, not thrown.
    it "reports a link it may not create, instead of throwing" $ withSystemTempDirectory "l4-shadow" \tmp -> do
      let locked = tmp </> "locked"
          target = tmp </> "locked-target.l4"
          open' = setOwnerWritable True (setOwnerSearchable True (setOwnerReadable True emptyPermissions))
      createDirectoryIfMissing True locked
      writeFile target poison
      setPermissions locked emptyPermissions
      r <- tryLink target (locked </> "prelude.l4") `finally` setPermissions locked open'
      case r of
        Left why -> why `shouldSatisfy` ("cannot create a symbolic link" `isInfixOf`)
        Right () -> pendingWith "this account can make a link in a read-only folder (root, or a platform that ignores the mode)"

    it "dereferences symlinks when naming the shadowed copy" $ withSystemTempDirectory "l4-shadow" \tmp -> do
      let target = tmp </> "poison-target.l4"
      writeFile target poison
      realTarget <- canonicalizePath target
      xdgHome <- mkXdgStore tmp "prelude.l4" \p -> linkOrPending target p
      Output code _sout serr <- runL4WithXdgHome xdgHome bin ["check", shadowEmbeddedEntry]
      code `shouldBe` ExitSuccess
      -- The warning must print the symlink's real target, so a reader can see
      -- WHICH checkout/file a machine-global entry actually points at.
      serr `shouldSatisfy` (realTarget `isInfixOf`)

    it "a project-local prelude override still outranks the embedded stdlib" $ withSystemTempDirectory "l4-shadow" \tmp -> do
      xdgHome <- mkXdgStore tmp "unused.txt" \_ -> pure ()
      Output code sout serr <- runL4WithXdgHome xdgHome bin ["check", shadowSiblingEntry]
      -- main.l4 uses `shadow marker`, defined only in the fixture's local
      -- prelude.l4 — this checks clean iff the project-scoped copy won.
      case code of
        ExitSuccess -> pure ()
        ExitFailure n -> expectationFailure $
          "Expected the project-local prelude override to win, but l4 exited "
          ++ show n ++ "\n--- stdout ---\n" ++ sout
          ++ "\n--- stderr ---\n" ++ serr

    it "identical copies do not warn (content gate, non-embedded module)" $ withSystemTempDirectory "l4-shadow" \tmp -> do
      -- `shadow-extra` is NOT an embedded module; it exists beside the
      -- importing file AND in the XDG store, byte-identical. Two sources, one
      -- content: the Option E warning must stay silent.
      localCopy <- readFile (fixtureDir </> "library-shadow" </> "xdg-extra" </> "shadow-extra.l4")
      xdgHome <- mkXdgStore tmp "shadow-extra.l4" \p -> writeFile p localCopy
      Output code _sout serr <- runL4WithXdgHome xdgHome bin ["check", shadowExtraEntry]
      code `shouldBe` ExitSuccess
      serr `shouldSatisfy` (not . ("Multiple differing copies" `isInfixOf`))

    it "differing copies of the same non-embedded module do warn" $ withSystemTempDirectory "l4-shadow" \tmp -> do
      xdgHome <- mkXdgStore tmp "shadow-extra.l4" \p ->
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
  -- that an EMBEDDED library imports. Both gaps hid live precedence inversions.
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
      -- It used to. With rootDirectory ".", the root candidate URI for `prelude`
      -- normalised to exactly the key the embedded stdlib was registered under,
      -- and the VFS tier hit it before library resolution ran — so this exited 1
      -- with "I could not find a definition for the identifier `shadow marker`".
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
    it "a bare entry path still brings the stdlib's names into scope" $ withSystemTempDirectory "l4-bare-entry-stdlib-names" \work -> do
      writeFile (work </> "total.l4") (unlines ["IMPORT prelude", "", "#EVAL sum (LIST 1, 2, 3)"])
      Output code sout serr <- runL4EmbeddedOnlyIn (Just work) bin ["run", "total.l4"]
      let combined = sout ++ "\n" ++ serr
      when ("could not find a definition" `isInfixOf` combined) $
        expectationFailure ("`sum` was not in scope after IMPORT prelude:\n" ++ combined)
      code `shouldBe` ExitSuccess

    -- One module name, one source — including for importers that are themselves
    -- embedded libraries. embedded-importer/daydate.l4 is a deliberately
    -- narrower override of a module the embedded `actus-schedule` imports and
    -- uses; binding `actus-schedule` to it must surface an arity error against
    -- `actus-schedule` itself. Before the fix this checked CLEAN: `main` saw the
    -- project `daydate` while `actus-schedule` quietly kept the embedded one.
    --
    -- The positive control is the `embedded-diamond` test above: the same
    -- embedded closure with no project override checks clean.
    let expectEmbeddedImporterSeesOverride label run =
          it label $ do
            Output code sout serr <- run
            case code of
              ExitFailure _ -> pure ()
              ExitSuccess -> expectationFailure $
                "Expected the embedded importer to be type-checked against the\
                \ project-local daydate override (and so to report an arity\
                \ error), but l4 exited 0 — one module name resolved to two\
                \ different sources in one build."
                ++ "\n--- stdout ---\n" ++ sout
                ++ "\n--- stderr ---\n" ++ serr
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

  -- smucclaw/l4-ide#971: an IMPORT that resolves to nothing has to say so, and a
  -- candidate URI has to read back as the path it was built from.
  --
  -- Every fixture here is written at run time and run with a RELATIVE entry path,
  -- because that is the only regime the URI defect lives in. The CLI takes its
  -- root directory from `takeDirectory` of the entry path, so `l4 run
  -- importer.l4` from inside the project makes every candidate path relative --
  -- and a relative `file:` URI cannot carry a percent-escape without losing it
  -- (see `roundTrippingFileUri` in LSP.L4.Rules). Handed the very same files by
  -- an ABSOLUTE path, the bug does not reproduce at all, which is why a suite
  -- whose fixture paths all carry a directory component could not see it.
  --
  -- The basename that triggers it here is ASCII, with a SPACE in it. The defect
  -- was found with Hebrew module names, but Hebrew is not the cause: any basename
  -- that percent-escapes is lost the same way, and a space keeps a non-ASCII
  -- FILENAME out of this suite, where it would depend on the runner's filesystem
  -- encoding rather than on the code under test. jl4-lsp-test's ImportUriSpec
  -- covers the non-ASCII spelling directly, at the string level, where no locale
  -- is involved.
  describe "l4 IMPORT resolution failures (#971)" $ do
    let sandbox name files act = withSystemTempDirectory name \dir -> do
          mapM_ (\(nm, body) -> BS.writeFile (dir </> nm) (TE.encodeUtf8 (T.pack body))) files
          act dir
        -- A library whose basename percent-escapes. It is ordinary L4 otherwise.
        doubler = unlines
          [ "GIVEN n IS A NUMBER"
          , "GIVETH A NUMBER"
          , "`double it` n MEANS n TIMES 2"
          ]
        runIn dir args = do
          absDir <- makeAbsolute dir
          runL4EmbeddedOnlyIn (Just absDir) bin args

    it "resolves an import whose basename needs percent-escaping" $
      sandbox "l4-971-escaping"
        [ ("my mod.l4", doubler)
        , ("importer.l4", "IMPORT `my mod`\n#ASSERT `double it` 3 EQUALS 6\n")
        ] \dir -> do
          Output code sout serr <- runIn dir ["run", "importer.l4"]
          -- Before the fix this exited 1 with "I could not find a definition for
          -- the identifier `double it`": the file WAS found on disk, and the URI
          -- handed downstream read back as the literal name "my%20mod.l4".
          case code of
            ExitSuccess -> pure ()
            ExitFailure n -> expectationFailure $
              "Expected `my mod` to resolve, but l4 exited " ++ show n
              ++ "\n--- stdout ---\n" ++ sout
              ++ "\n--- stderr ---\n" ++ serr
          sout `shouldSatisfy` ("assertion satisfied" `isInfixOf`)

    it "reports an import of such a module that is genuinely broken" $
      sandbox "l4-971-escaping-broken"
        [ ("bad mod.l4", "THIS IS NOT L4 @@@\n")
        , ("importer.l4", "IMPORT `bad mod`\n")
        ] \dir -> do
          -- The sharper half of the same defect: the import "resolved", the
          -- imported module was never read, and nothing complained. Exit 0.
          Output code sout serr <- runIn dir ["run", "importer.l4"]
          code `shouldSatisfy` (/= ExitSuccess)
          -- and the error must name the module that is actually broken
          (sout ++ serr) `shouldSatisfy` ("bad mod.l4" `isInfixOf`)

    it "fails, naming the module and where it looked, when an import resolves to nothing" $
      sandbox "l4-971-missing"
        [ ("importer.l4", "IMPORT `zz no such module 971`\n#ASSERT `double it` 3 EQUALS 6\n") ]
        \dir -> do
          Output code _sout serr <- runIn dir ["run", "importer.l4"]
          code `shouldSatisfy` (/= ExitSuccess)
          serr `shouldSatisfy`
            ("could not find a module with this name: zz no such module 971" `isInfixOf`)
          serr `shouldSatisfy` ("I have tried the following locations" `isInfixOf`)
          -- The message has to be reachable. Until #971 an unresolved import was
          -- reported as the importing module's own URI, so this run also said
          -- "Your module depends on itself" -- TWICE on this fixture, against one
          -- copy of the message that says what is wrong. (Measured 2026-09-21 on
          -- a binary built at 57286d988: this fixture 2 under both `run` and
          -- `check`; the unreferenced fixture below 3 under `run` and 1 under
          -- `check`. The count is a function of how many rules ask for the
          -- import, so it is a symptom to read rather than a constant: what is
          -- asserted is that it is now zero.)
          serr `shouldSatisfy` (not . ("depends on itself" `isInfixOf`))

    it "fails even when nothing in the module reads the unresolved import" $
      sandbox "l4-971-missing-unreferenced"
        [ ("importer.l4", "IMPORT `zz no such module 971`\n") ]
        \dir -> do
          -- This is the case the issue is named for: with no reference to the
          -- import there is no undefined-identifier error to notice, so the exit
          -- code is the whole signal. It has always been 1 here; the golden suite
          -- is the harness that could not see it (jl4/tests/Main.hs, checkFile).
          Output code sout serr <- runIn dir ["run", "importer.l4"]
          case code of
            ExitFailure _ -> pure ()
            ExitSuccess -> expectationFailure $
              "An IMPORT that resolves to nothing left the module green."
              ++ "\n--- stdout ---\n" ++ sout
              ++ "\n--- stderr ---\n" ++ serr
          serr `shouldSatisfy`
            ("could not find a module with this name: zz no such module 971" `isInfixOf`)

    it "lists each location it looked in once, not once per tier" $
      sandbox "l4-971-duplicate-locations"
        [ ("importer.l4", "IMPORT `zz no such module 971`\n") ]
        \dir -> do
          -- The message is a list of places to go and look, so a place listed
          -- twice is a reader sent somewhere they have already been. It happened
          -- because the in-memory tier keys a candidate by URI and the
          -- filesystem tiers key it by path: with the project root at the
          -- importing file's own directory -- which is what the CLI sets it to,
          -- from `takeDirectory` of the entry path -- those name one file, and
          -- the list printed `file://zz no such module 971.l4` above
          -- `zz no such module 971.l4`. A text-level `nub` cannot see that.
          --
          -- So this compares the entries as FILES, not as strings.
          absDir <- makeAbsolute dir
          Output _code _sout serr <- runIn dir ["check", "importer.l4"]
          let listed = locationsTried serr
              -- `project:` is the web IDE's own scheme and names no path.
              paths = filter (not . ("project:" `isPrefixOf`)) listed
              asFile e = normalise (if isAbsolute e then e else absDir </> e)
          listed `shouldSatisfy` (not . null)
          -- Every place looked in is named as a PATH. That is the property that
          -- rules out the same file appearing once as a VFS URI and once as a
          -- path: there is no URI left for it to appear as. Comparing the two
          -- spellings instead would mean percent-decoding a `file:` URI and
          -- resolving /var -> /private/var inside a test, to reach the same
          -- conclusion.
          filter ("file:" `isPrefixOf`) paths `shouldBe` []
          -- ...and no location is listed twice.
          nub (map asFile paths) `shouldBe` map asFile paths

    -- Two rules resolve every IMPORT: the one that builds the import graph
    -- (GetImportEdges) and the one that collects typecheck dependencies
    -- (GetImports). Each used to log "Module not found" at Warning, so one
    -- mistake printed two warnings, and both landed in `--json` diagnostics.
    it "warns once about an unresolved import, not once per rule that resolves it" $
      sandbox "l4-import-missing-warns-once"
        [ ("importer.l4", "IMPORT `zz no such module 971`\n") ]
        \dir -> do
          let warning = "Module not found: zz no such module 971"
              occurrences needle hay = length (filter (needle `isPrefixOf`) (tails hay))
          Output _code _sout serr <- runIn dir ["check", "importer.l4"]
          occurrences warning serr `shouldBe` 1
          -- `l4 check --json` and `l4 run --json` carry the Warning lines in
          -- `diagnostics`; each must carry this one once.
          Output _ checkJson _ <- runIn dir ["check", "--json", "importer.l4"]
          occurrences warning checkJson `shouldBe` 1
          Output _ runJson _ <- runIn dir ["run", "--json", "importer.l4"]
          occurrences warning runJson `shouldBe` 1
          -- `l4 ast` only parses, and a parse reads no import, so it says
          -- nothing about one.
          Output _ _ astErr <- runIn dir ["ast", "importer.l4"]
          occurrences warning astErr `shouldBe` 0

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

  -- smucclaw/l4-ide#1036: an IMPORT takes a module name, not a path, so a
  -- folder in front of the name is ignored. Since 2026-12-04 `l4` warns that
  -- it was (import/folder-ignored); the IMPORT resolves as before, so a
  -- project that keeps every module in one folder still checks and runs.
  -- Decided by Claude 2026-12-04, pending Meng's review.
  describe "l4 IMPORT: a folder in front of a module name (#1036)" $ do
    let sandbox name files act = withSystemTempDirectory name \dir -> do
          forM_ files \(nm, body) -> do
            createDirectoryIfMissing True (takeDirectory (dir </> nm))
            writeFile (dir </> nm) body
          act dir
        l4In dir args = do
          absDir <- makeAbsolute dir
          runL4EmbeddedOnlyIn (Just absDir) bin args
        firstLine = "This IMPORT is read as `helpers`: L4 ignores the folder `rules` in front of the module name, and looks for `helpers` where it looks for any module."
        occurrences needle hay = length (filter (needle `isPrefixOf`) (tails (filter (/= '\r') hay)))
        mainSrc = "IMPORT `rules/helpers`\n#EVAL helperMarker\n"

    it "checks a project that keeps its modules in one folder, and warns once" $
      sandbox "l4-1036-flat" [("helpers.l4", "DECIDE helperMarker IS 1\n"), ("main.l4", mainSrc)] \dir -> do
        Output code _ serr <- l4In dir ["check", "main.l4"]
        code `shouldBe` ExitSuccess
        occurrences firstLine serr `shouldBe` 1

    -- The case the warning is for: the IMPORT names the file in the folder,
    -- and gets the one beside main.l4.
    it "uses the module beside the file, not the one in the folder, and says so" $
      sandbox "l4-1036-both" [("helpers.l4", "DECIDE helperMarker IS 1\n"), ("rules/helpers.l4", "DECIDE helperMarker IS 2\n"), ("main.l4", mainSrc)] \dir -> do
        o@(Output code _ serr) <- l4In dir ["run", "main.l4"]
        code `shouldBe` ExitSuccess
        resultIn 1 o `shouldSatisfy` T.isInfixOf "Result:\n  1\n"
        occurrences firstLine serr `shouldBe` 1

    it "warns beside the not-found error when the module is only in the folder" $
      sandbox "l4-1036-only-in-folder" [("rules/helpers.l4", "DECIDE helperMarker IS 2\n"), ("main.l4", "IMPORT `rules/helpers`\n")] \dir -> do
        Output code _ serr <- l4In dir ["check", "main.l4"]
        code `shouldNotBe` ExitSuccess
        serr `shouldSatisfy` ("I could not find a module with this name: helpers" `isInfixOf`)
        occurrences firstLine serr `shouldBe` 1

    -- The control: no folder, no warning.
    it "says nothing for a module name alone" $
      sandbox "l4-1036-control" [("helpers.l4", "DECIDE helperMarker IS 1\n"), ("main.l4", "IMPORT helpers\n#EVAL helperMarker\n")] \dir -> do
        Output code _ serr <- l4In dir ["check", "main.l4"]
        code `shouldBe` ExitSuccess
        serr `shouldSatisfy` (not . ("ignores the folder" `isInfixOf`))

  -- `l4 export` and the DMN engine checks. Called here rather than with the
  -- other backends below because this is where those describes have always
  -- run, so the suite's output order is unchanged.
  DmnBpmn.spec bin

  -- The NLG footing. Two assertions, and the second is the one that matters:
  -- `l4 nlg` must be byte-identical to what jl4-test writes into the committed
  -- `.nlg.golden`. Only that equality lets the orchestrator's p7-tnr leg
  -- regenerate-and-diff instead of hashing a file it did not produce.
  describe "l4 nlg" $ do
    it "linearizes a clean module and exits 0" $ do
      Output code sout _ <- runL4 bin ["nlg", cleanFixture]
      code `shouldBe` ExitSuccess
      -- clean.l4 has no directives, so the payload is empty. That is the
      -- correct answer and not a failure: `nlg` linearizes DIRECTIVES.
      sout `shouldBe` ""

    it "refuses to emit prose for a module that does not typecheck" $
      expectFail bin ["nlg", errorFixture]

    it "reproduces the committed regcf NLG golden byte for byte" $
      expectGolden bin ["nlg", nlgRegcfSource] nlgRegcfGolden

    it "reproduces the committed regcf-wizard NLG golden byte for byte" $
      expectGolden bin ["nlg", nlgWizardSource] nlgWizardGolden

    -- Carried from main: two more modules whose committed .nlg.golden
    -- `l4 nlg` must reproduce.
    it "reproduces the committed promissory-note NLG golden byte for byte" $
      expectGolden bin ["nlg", nlgPromissorySource] nlgPromissoryGolden

    it "reproduces the committed directive-showcase NLG golden byte for byte" $
      expectGolden bin ["nlg", nlgShowcaseSource] nlgShowcaseGolden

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
  -- A rule under a section GIVEN has no GIVEN of its own, so an @nlg on its own
  -- line above it is its sentence, as for any rule with no GIVEN; one indented
  -- under the section GIVEN is the binder's. This is a port decision, assumed,
  -- not ruled (2026-11-01, legalese/l4-ide#802 to unstable).
  describe "an @nlg on its own line above a rule under a section GIVEN" $ do
    it "is that rule's sentence, and one indented under the GIVEN is the binder's" $ do
      Output code sout _ <- runL4 bin ["nlg", nlgOwnLineSectionGivenFixture]
      code `shouldBe` ExitSuccess
      let out = map (filter (/= '\r')) (lines sout)
      out `shouldSatisfy` any ("the age of the applicant" `isPrefixOf`)
      -- The rule above used to take these two, so they read as bare names.
      out `shouldSatisfy` any ("the applicant's age again" `isPrefixOf`)
      out `shouldSatisfy` any ("the constant seven" `isPrefixOf`)
      out `shouldSatisfy` any ("the claimant is a minor where the claimant's age in years is 3" `isInfixOf`)

    -- `l4 render` used to leave `age again` out: a rule with no GIVEN of its
    -- own whose body is a call counted as test data once an #EVAL named it.
    -- `seven` is a bare literal that only an #EVAL names, which is test data on
    -- main and unstable alike, and stays out even with an @nlg (assumed, not
    -- ruled, 2026-11-01).
    it "renders every rule under the section GIVEN, with its sentence" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", nlgOwnLineSectionGivenFixture]
      code `shouldBe` ExitSuccess
      let out = map (filter (/= '\r')) (lines sout)
      out `shouldSatisfy` any ("The age of the applicant means" `isInfixOf`)
      out `shouldSatisfy` any ("The applicant's age again means the age of the applicant." `isInfixOf`)
      out `shouldSatisfy` any ("The claimant is a minor if" `isInfixOf`)
      out `shouldNotSatisfy` any ("seven" `isInfixOf`)

  describe "l4 render of a rule that a directive names" $ do
    let rows = do
          Output code sout _ <- runL4 bin ["render", "--format", "text", renderSectionGivenEvalFixture]
          code `shouldBe` ExitSuccess
          pure (map (filter (/= '\r')) (lines sout))

    it "keeps a rule under a section GIVEN whose body calls another rule" $ do
      out <- rows
      out `shouldSatisfy` any ("The person is an adult if age is at least 18." `isInfixOf`)
      out `shouldSatisfy` any ("The person may vote" `isInfixOf`)
      out `shouldSatisfy` any ("May stand" `isInfixOf`)

    -- Such a rule is often a named-argument call to a rule under another
    -- section GIVEN. With no herald on that rule it used to read as a record
    -- construction ("F is a g with: foo — foo").
    it "reads a named-argument call to a rule as a call, not a record" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", sectionGivenBridgeSource]
      code `shouldBe` ExitSuccess
      let out = map (filter (/= '\r')) (lines sout)
      out `shouldSatisfy` any ("1. F means g where foo is foo." `isSuffixOf`)
      out `shouldNotSatisfy` any ("is a g with" `isInfixOf`)

    it "still leaves out a constant that only a directive names" $ do
      out <- rows
      out `shouldSatisfy` any ("Twice " `isInfixOf`)
      out `shouldNotSatisfy` any ("doubled fee" `isInfixOf`)
      out `shouldNotSatisfy` any ("test age" `isInfixOf`)

  -- The operands of a mixfix call go in its pattern's slots, whatever the
  -- operands are. A call whose first operand was itself a call used to reach
  -- the renderer as a plain function, and lost its subject.
  describe "l4 render of a mixfix call whose operand is a call" $ do
    let rows = do
          Output code sout _ <- runL4 bin ["render", "--format", "text", renderMixfixOperandFixture]
          code `shouldBe` ExitSuccess
          pure (map (filter (/= '\r')) (lines sout))
        hasRow r = (`shouldSatisfy` any (r `isSuffixOf`))

    it "puts each operand in its slot" $ do
      out <- rows
      hasRow "(a) the day x is on or before the day y;" out
      hasRow "(b) (the day x plus days 12) is on or before the day y;" out
      hasRow "(c) the day y is on or before (the day x plus days 12);" out
      hasRow "(d) (the day y plus days 1) is on or before (the day x plus days 12); and" out
      hasRow "(e) (the day x plus days 2) precedes the day y." out

    -- A slot holding a call of two or more arguments, or a built-in operator, is
    -- bracketed. Without that, a left-nested and a right-nested call read the
    -- same, for two different numbers (85 and 95).
    it "brackets a slot that holds a call, so left and right nesting read apart" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", renderMixfixNestedFixture]
      code `shouldBe` ExitSuccess
      let out = map (filter (/= '\r')) (lines sout)
          rowOf w = headOr "" [ l | l <- out, ("Net " <> w <> " means") `isInfixOf` l ]
      rowOf "one" `shouldSatisfy` ("Net one means ([price] reduced by [discount]) reduced by [rebate]." `isSuffixOf`)
      rowOf "two" `shouldSatisfy` ("Net two means [price] reduced by ([discount] reduced by [rebate])." `isSuffixOf`)
      rowOf "three" `shouldSatisfy` ("Net three means (price + discount) reduced by [rebate]." `isSuffixOf`)
      rowOf "four" `shouldSatisfy` ("Net four means (Money where amount is 100 and cur is SGD) less 5." `isSuffixOf`)
      drop 7 (rowOf "one") `shouldNotBe` drop 7 (rowOf "two")

    -- A denial, a choice, a list joined on, or a joined list in a slot reads as
    -- more than one thing too. Each pair below has two values; while those slots
    -- took no brackets, each pair read as one sentence (the round-3 refuter's G1
    -- and G2). A rule's reading is its whole entry, less its name.
    it "brackets a slot that holds a denial, a choice or a list, so each pair reads apart" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", renderMixfixNestedFixture]
      code `shouldBe` ExitSuccess
      let out = map (filter (/= '\r')) (lines sout)
          entryOf name = case dropWhile (not . ((". " <> name <> " ") `isInfixOf`)) out of
            (h : rest) -> unwords (drop 1 (dropWhile (/= lastWord name) (words h)))
                            <> concat (takeWhile (not . null) rest)
            []         -> ""
          lastWord name = case reverse (words name) of { (w : _) -> w; [] -> "" }
      forM_ [("Neg right", "Neg whole"), ("Multi left", "Multi whole"), ("If left", "If right")
           , ("Cons left", "Cons right"), ("Join left", "Join right")] $ \ (l, r) -> do
        entryOf l `shouldNotBe` ""
        entryOf l `shouldNotBe` entryOf r
      entryOf "Neg right" `shouldSatisfy` ("(b) yes as well as (no is false)." `isSuffixOf`)
      entryOf "Neg whole" `shouldSatisfy` ("(b) yes as well as no is false." `isSuffixOf`)
      entryOf "Multi left" `shouldSatisfy` ("(b) (it is not the case that is big for 5) as well as no." `isSuffixOf`)
      -- A mixfix call that is an operand of arithmetic is bracketed as a whole
      -- too (legalese/l4-ide#804's operand rule), around the slot's own brackets.
      entryOf "If left" `shouldBe` "equals 0 + ((if c then base else 7) reduced by [r])."
      entryOf "Cons left" `shouldBe` "means (1 followed by nums) then also [ys]."
      entryOf "Cons right" `shouldBe` "means 1 followed by nums then also [ys]."
      entryOf "Join left" `shouldBe` "means (nums followed by nums) then also [ys]."

    it "reads a section GIVEN's input in a slot as a blank, as a rule's own input" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", renderSectionGivenBlanksFixture]
      code `shouldBe` ExitSuccess
      let out = map (filter (/= '\r')) (lines sout)
      out `shouldSatisfy` any ("Net income means [income] reduced by 10." `isSuffixOf`)
      out `shouldSatisfy` any ("Check if [income] is above the age." `isSuffixOf`)

    -- A section GIVEN is unstable's way to write what main writes as an ASSUME,
    -- and #803 opens a document with what it takes as given. The checker's
    -- ASSUMEs for the section are stripped, so the section states its inputs.
    -- An input is declared by its type and answered for each case, so each line
    -- carries its type and the lead does not say the input holds (#1156).
    it "states a section GIVEN's inputs as supplied for each case, with their types" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", renderSectionGivenBlanksFixture]
      code `shouldBe` ExitSuccess
      filter (/= '\r') sout `shouldSatisfy`
        ("The following are supplied for each case:\n\n1. Age (number).\n\n2. Income (number)." `isInfixOf`)

    -- A built-in type is said in brackets; a record, a predicate written with
    -- arguments, a function and a type variable keep their bare name.
    it "puts a built-in type in brackets after an input, and leaves a record and a predicate bare" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", renderInputTypesFixture]
      code `shouldBe` ExitSuccess
      let out = filter (/= '\r') sout
      out `shouldSatisfy` ("1. The person is a body corporate (yes or no)." `isInfixOf`)
      out `shouldSatisfy` ("2. The person's names (list of text)." `isInfixOf`)
      out `shouldSatisfy` ("3. The person's age in years (number, if any)." `isInfixOf`)
      out `shouldSatisfy` ("4. The applicant." `isInfixOf`)
      out `shouldSatisfy` ("5. The person's scores." `isInfixOf`)
      out `shouldSatisfy` ("6. N is licensed." `isInfixOf`)

    -- The lead and the type words are the renderer's, so --lang he translates them
    -- once the module has any Hebrew wording. "list of" read "the list" before.
    it "says the lead and a list's type in Hebrew when the module has Hebrew wording" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", "--lang", "he", renderInputTypesFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("\1500\1492\1500\1503 \1492\1504\1514\1493\1504\1497\1501 \1492\1504\1502\1505\1512\1497\1501 \1489\1499\1500 \1502\1511\1512\1492 \1493\1502\1511\1512\1492:" `isInfixOf`)
      sout `shouldSatisfy` ("(\1512\1513\1497\1502\1492 \1513\1500 \1496\1511\1505\1496)" `isInfixOf`)

  -- FULFILLED is a keyword of the language. A result of it ends the sentence with no
  -- word of its own, so the text does not print the keyword, and the JSON form still
  -- says the arm is fulfilled (smucclaw/l4-ide#1165).
  describe "a result of FULFILLED in the text of a rule" $ do
    let renderOf fmt = runL4 bin ["render", "--format", fmt, renderFulfilledFixture]

    it "reads an ELSE FULFILLED as no arm, so one branch left is a sentence" $ do
      Output code sout _ <- renderOf "text"
      code `shouldBe` ExitSuccess
      let out = filter (/= '\r') sout
      out `shouldSatisfy` (unlines ["1. A conditional duty is: if the file is sensitive, Alpha must keep the file."] `isInfixOf`)

    it "drops an OTHERWISE FULFILLED arm and keeps the other arms listed" $ do
      Output _ sout _ <- renderOf "text"
      let out = filter (/= '\r') sout
      out `shouldSatisfy` (unlines
        [ "2. Several branches is:"
        , "    (a) If the file is sensitive: Alpha must keep the file;"
        , "    (b) Otherwise, if the sender is a party: Beta must send the notice." ] `isInfixOf`)

    -- A HENCE FULFILLED is the default after every modal, and so is a LEST FULFILLED
    -- after MAY, so the text says nothing of them. After MUST, SHANT and DO the
    -- default of a LEST is BREACH, so a LEST FULFILLED there changes what happens
    -- when the deadline passes, and the text says that nothing further is owed.
    it "reads a HENCE FULFILLED as nothing, and a LEST FULFILLED after MAY" $ do
      Output _ sout _ <- renderOf "text"
      let out = filter (/= '\r') sout
      out `shouldSatisfy` (unlines ["10. A permission that lapses provides that Alpha may keep the file within 30."] `isInfixOf`)

    it "keeps a LEST FULFILLED after MUST, SHANT and DO, as nothing further is owed" $ do
      Output _ sout _ <- renderOf "text"
      let out = filter (/= '\r') sout
      out `shouldSatisfy` (unlines ["3. A duty that ends either way provides that Alpha must keep the file within 30. Failing that, nothing further is owed."] `isInfixOf`)
      out `shouldSatisfy` (unlines ["11. A prohibition that is waived provides that Alpha must not send the notice within 30. If that is done, nothing further is owed."] `isInfixOf`)
      out `shouldSatisfy` (unlines ["12. A bare action that is waived provides that Alpha shall keep the file within 30. Failing that, nothing further is owed."] `isInfixOf`)
      out `shouldSatisfy` (not . ("FULFILLED" `isInfixOf`))

    -- A condition or a case read out over results that all owe nothing suggests that
    -- something is owed when it does not hold.
    it "reads a CONSIDER, or nested IFs, whose every result is FULFILLED as nothing further owed" $ do
      Output _ sout _ <- renderOf "text"
      let out = filter (/= '\r') sout
      out `shouldSatisfy` (unlines ["16. A consider that decides nothing means nothing further is owed."] `isInfixOf`)
      out `shouldSatisfy` (unlines ["17. Nested conditions that decide nothing means nothing further is owed."] `isInfixOf`)
      out `shouldSatisfy` (unlines ["19. Two results that owe nothing means nothing further is owed."] `isInfixOf`)

    -- A value that matches no case stops the run, so "nothing further is owed" would
    -- say more than the rule does.
    it "lists the cases of a CONSIDER with no OTHERWISE, although each is FULFILLED" $ do
      Output _ sout _ <- renderOf "text"
      let out = filter (/= '\r') sout
      out `shouldSatisfy` (unlines
        [ "22. A consider with no otherwise depends on the role:"
        , "    (a) If the role is Alpha: nothing further is owed;"
        , "    (b) If the role is Beta: nothing further is owed."
        ] `isInfixOf`)
      Output _ nout _ <- runL4 bin ["nlg", renderFulfilledFixture]
      lines (filter (/= '\r') nout) `shouldSatisfy` ("consider the case distinctions of `Alpha` :  when `Alpha` has  then `FULFILLED`. when `Beta` has  then `FULFILLED`" `elem`)

    -- Dropped, the last arm would leave a condition over results that owe nothing.
    it "says a last arm that owes nothing where the other results are FULFILLED too" $ do
      Output _ sout _ <- renderOf "text"
      let out = filter (/= '\r') sout
      out `shouldSatisfy` (unlines
        [ "23. A last arm after an open consider is:"
        , "    (a) If the file is sensitive: depending on the role:"
        , "        (i) If the role is Alpha: nothing further is owed;"
        , "        (ii) If the role is Beta: nothing further is owed;"
        , "    (b) Otherwise: nothing further is owed."
        ] `isInfixOf`)
      out `shouldSatisfy` (unlines
        [ "24. An otherwise after an open consider is:"
        , "    (a) If the file is sensitive: depending on the role:"
        , "        (i) If the role is Alpha: nothing further is owed;"
        , "        (ii) If the role is Beta: nothing further is owed;"
        , "    (b) Otherwise: nothing further is owed."
        ] `isInfixOf`)
      out `shouldSatisfy` (unlines
        [ "    (b) Otherwise: nothing further is owed."
        , ""
        , "26. A ror of results that owe nothing means nothing further is owed."
        ] `isInfixOf`)
      Output _ nout _ <- runL4 bin ["nlg", renderFulfilledFixture]
      lines (filter (/= '\r') nout) `shouldSatisfy` ("if `FALSE` then consider the case distinctions of `Alpha` :  when `Alpha` has  then `FULFILLED`. when `Beta` has  then `FULFILLED` else `FULFILLED`" `elem`)

    -- Kept, an arm that owes nothing just before the dropped one would name the one
    -- case in which nothing is owed and pass over the rest.
    it "leaves out, with a last arm that owes nothing, the arms just before it that do" $ do
      Output _ sout _ <- renderOf "text"
      let out = filter (/= '\r') sout
      out `shouldSatisfy` (unlines
        [ "27. An arm before an otherwise is: if the file is sensitive, Alpha must keep the file."
        , ""
        , "28. A case before an otherwise depends on the role:"
        , "    (a) If the role is Alpha: Alpha must keep the file."
        , ""
        , "29. Every arm but the first is: if the file is sensitive, Alpha must keep the file."
        ] `isInfixOf`)
      Output _ nout _ <- runL4 bin ["nlg", renderFulfilledFixture]
      let nlg = lines (filter (/= '\r') nout)
      nlg `shouldSatisfy` ("if `FALSE` then party `Alpha` must `send the notice` has " `elem`)
      nlg `shouldSatisfy` ("consider the case distinctions of `Gamma` :  when `Alpha` has  then party `Alpha` must `keep the file` has " `elem`)

    it "keeps such an arm where a later one owes something, or where the arm left last would owe nothing" $ do
      Output _ sout _ <- renderOf "text"
      let out = filter (/= '\r') sout
      out `shouldSatisfy` (unlines
        [ "30. An arm in the middle is:"
        , "    (a) If the file is sensitive: Alpha must keep the file;"
        , "    (b) Otherwise, if the sender is a party: nothing further is owed;"
        , "    (c) Otherwise, if the file is sensitive: Beta must send the notice."
        , ""
        , "31. A last arm that owes something is:"
        , "    (a) If the file is sensitive: Alpha must keep the file;"
        , "    (b) Otherwise, if the sender is a party: nothing further is owed;"
        , "    (c) Otherwise: Beta must send the notice."
        , ""
        , "32. An open consider before the last arm is:"
        , "    (a) If the file is sensitive: Alpha must keep the file;"
        , "    (b) Otherwise, if the sender is a party: depending on the role:"
        , "        (i) If the role is Alpha: nothing further is owed;"
        , "        (ii) If the role is Beta: nothing further is owed;"
        , "    (c) Otherwise: nothing further is owed."
        ] `isInfixOf`)
      Output _ nout _ <- runL4 bin ["nlg", renderFulfilledFixture]
      let nlg = lines (filter (/= '\r') nout)
      nlg `shouldSatisfy` ("if `FALSE` then party `Alpha` must `keep the file` has  if `FALSE` then `FULFILLED` if `FALSE` then party `Beta` must `send the notice` has " `elem`)
      -- With no OTHERWISE nothing is dropped, so no case is.
      out `shouldSatisfy` (unlines
        [ "34. Cases with no otherwise depends on the role:"
        , "    (a) If the role is Alpha: Alpha must keep the file;"
        , "    (b) If the role is Beta: nothing further is owed."
        ] `isInfixOf`)
      nlg `shouldSatisfy` ("consider the case distinctions of `Beta` :  when `Alpha` has  then party `Alpha` must `keep the file` has . when `Beta` has  then `FULFILLED`" `elem`)

    -- The text says "means" of a CONSIDER it does not read out.
    it "gives a CONSIDER that owes nothing the text's connector in the JSON form" $ do
      Output _ sout _ <- renderOf "json"
      sout `shouldSatisfy` ("\"connector\":\"means\",\"heading\":\"a consider that decides nothing\"" `isInfixOf`)
      sout `shouldSatisfy` ("\"connector\":\"is determined by\",\"heading\":\"a consider with no otherwise\"" `isInfixOf`)

    it "leaves out a last arm that owes nothing at any depth" $ do
      Output _ sout _ <- renderOf "text"
      let out = filter (/= '\r') sout
      out `shouldSatisfy` (unlines ["18. A last arm that decides nothing is: if the file is sensitive, Alpha must keep the file."] `isInfixOf`)

    it "says FULFILLED in words inside the sentence of a contract in an expression" $ do
      Output _ sout _ <- renderOf "text"
      let out = filter (/= '\r') sout
      out `shouldSatisfy` (unlines ["20. Results that owe nothing inside an expression means given due then if due is greater than 1 then nothing further is owed else party Alpha must keep the file has within due lest nothing further is owed and nothing further is owed."] `isInfixOf`)
      out `shouldSatisfy` (unlines ["21. A case inside an expression means given who then consider the case distinctions of who: when Alpha has then party Alpha must keep the file has."] `isInfixOf`)
      out `shouldSatisfy` (unlines ["33. An earlier case inside an expression means given who then consider the case distinctions of who: when Beta has then nothing further is owed. when Alpha has then party Alpha must keep the file has."] `isInfixOf`)
      out `shouldSatisfy` (not . ("FULFILLED" `isInfixOf`))

    -- "nothing further is owed" has to reach the phrasebook as one phrase; read a
    -- word at a time it came out half translated.
    it "says it in Hebrew inside the sentence of a contract, in the text and in l4 nlg" $ do
      let phrase = "\1513\1488\1501 \1500\1488 \1499\1503 \1488\1497\1503 \1495\1493\1489\1492 \1504\1493\1505\1508\1514"
      Output _ sout _ <- runL4 bin ["render", "--format", "text", "--lang", "he", renderFulfilledFixture]
      sout `shouldSatisfy` (phrase `isInfixOf`)
      Output _ nout _ <- runL4 bin ["nlg", "--lang", "he", renderFulfilledFixture]
      nout `shouldSatisfy` (phrase `isInfixOf`)

    it "reads a ladder that owes nothing as FULFILLED alone in l4 nlg" $ do
      Output _ sout _ <- runL4 bin ["nlg", renderFulfilledFixture]
      let out = lines (filter (/= '\r') sout)
      length (filter (== "`FULFILLED`") out) `shouldBe` 2
      -- Two of the #EVALs are a MAY whose LEST owes nothing; one writes it bare and
      -- one as a condition.
      length (filter (== "party `Alpha` may `keep the file` has  within 30") out) `shouldBe` 2

    it "keeps a LEST BREACH, which is the default, as it was" $ do
      Output _ sout _ <- renderOf "text"
      let out = filter (/= '\r') sout
      out `shouldSatisfy` (unlines ["13. A duty with its breach written out provides that Alpha must keep the file within 30. Failing that, the obligation is breached."] `isInfixOf`)

    it "reads a condition whose every result is FULFILLED as nothing further owed" $ do
      Output _ sout _ <- renderOf "text"
      let out = filter (/= '\r') sout
      out `shouldSatisfy` (unlines ["14. A condition that decides nothing means nothing further is owed."] `isInfixOf`)

    it "leaves the row for FULFILLED out of a decision table, and keeps the other rows" $ do
      Output _ sout _ <- renderOf "text"
      let out = filter (/= '\r') sout
      out `shouldSatisfy` (unlines
        [ "7. A table of branches is:"
        , "    | Condition                           | Result          |"
        , "    |-------------------------------------|-----------------|"
        , "    | the file is sensitive               | the first duty  |"
        , "    | otherwise, if the sender is a party | the second duty |"
        ] `isInfixOf`)
      out `shouldSatisfy` (unlines
        [ "8. A table of cases depends on the role:"
        , "    | the role | Result          |"
        , "    |----------|-----------------|"
        , "    | Alpha    | the first duty  |"
        , "    | Beta     | the second duty |"
        , "    | Gamma    | the first duty  |"
        ] `isInfixOf`)
      out `shouldSatisfy` (unlines
        [ "9. A short consider depends on the role:"
        , "    (a) If the role is Alpha: Alpha must keep the file."
        ] `isInfixOf`)

    it "says nothing further is owed where the sentence needs a result" $ do
      Output _ sout _ <- renderOf "text"
      let out = filter (/= '\r') sout
      out `shouldSatisfy` (unlines
        [ "4. A duty that is waived first is:"
        , "    (a) If the file is sensitive: nothing further is owed;"
        , "    (b) Otherwise: Alpha must keep the file." ] `isInfixOf`)

    it "keeps FULFILLED in the JSON form, as it was" $ do
      Output code sout _ <- renderOf "json"
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("\"text\":\"`FULFILLED`\"" `isInfixOf`)

    -- A contract inside another expression is one sentence, which is the leaf of
    -- the JSON form as well as the text, so the two leave out the same words.
    it "leaves out a HENCE FULFILLED in the sentence of a contract inside an expression, in the text and in its JSON leaf" $ do
      Output _ sout _ <- renderOf "text"
      sout `shouldSatisfy` ("within due lest breach." `isInfixOf`)
      Output _ jout _ <- renderOf "json"
      jout `shouldSatisfy` ("within `due` lest breach\"" `isInfixOf`)

    it "reads the same in Akoma Ntoso" $ do
      Output _ sout _ <- renderOf "akn"
      sout `shouldSatisfy` ("<p>is: if the file is sensitive, Alpha must keep the file.</p>" `isInfixOf`)
      sout `shouldSatisfy` (not . ("FULFILLED" `isInfixOf`))

    it "leaves out an else, a hence, an other case and a MAY's lest that are FULFILLED in l4 nlg" $ do
      Output code sout _ <- runL4 bin ["nlg", renderFulfilledFixture]
      code `shouldBe` ExitSuccess
      let out = lines (filter (/= '\r') sout)
      out `shouldSatisfy` any ("if `TRUE` then party `Alpha` must `keep the file`" `isInfixOf`)
      out `shouldSatisfy` ("party `Alpha` may `keep the file` has  within 30" `elem`)
      out `shouldSatisfy` ("consider the case distinctions of `Alpha` :  when `Alpha` has  then party `Alpha` must `keep the file` has " `elem`)
      -- The one else that stays is beside a CONSIDER with no OTHERWISE, asserted
      -- where that is.
      filter (\l -> any (`isInfixOf` l) ["else", "hence", "other case"]) out
        `shouldBe`
          [ "if `FALSE` then consider the case distinctions of `Alpha` :  when `Alpha` has  then `FULFILLED`. when `Beta` has  then `FULFILLED` else `FULFILLED`"
          , "if `FALSE` then party `Beta` must `send the notice` has  else if `FALSE` then consider the case distinctions of `Beta` :  when `Alpha` has  then `FULFILLED`. when `Beta` has  then `FULFILLED` else `FULFILLED`"
          ]

    it "keeps the lest of a MUST or a SHANT that is FULFILLED in l4 nlg, in the words of l4 render" $ do
      Output _ sout _ <- runL4 bin ["nlg", renderFulfilledFixture]
      let out = lines (filter (/= '\r') sout)
      out `shouldSatisfy` ("party `Alpha` must `keep the file` has  within 30 lest nothing further is owed" `elem`)
      out `shouldSatisfy` ("party `Alpha` must not `send the notice` has  within 30 lest nothing further is owed" `elem`)

  -- A constant's wording is one wording, wherever the constant is named
  -- (smucclaw/l4-ide#1142). Each kind of constant is one row of the fixture.
  describe "a %slot% that names a constant with an @nlg wording" $ do
    let renderText = do
          Output code sout _ <- runL4 bin ["render", "--format", "text", renderConstantSlotFixture]
          code `shouldBe` ExitSuccess
          pure (filter (/= '\r') sout)

    it "reads an enum constructor's wording, as the party of a rule does" $ do
      out <- renderText
      out `shouldSatisfy` ("The Customer has repaid the loan if balance is 0." `isInfixOf`)
      out `shouldSatisfy` ("provides that the Customer must send the notice within one day." `isInfixOf`)

    it "reads a number constant's and a value constant's wording" $ do
      out <- renderText
      out `shouldSatisfy`
        ("The Customer sends the notice within one day after dispatch, under the law of Singapore provides that" `isInfixOf`)

    it "reads a constant that is a sentence, and leaves a constant with no wording by its name" $ do
      out <- renderText
      out `shouldSatisfy`
        ("After one day and reminder period days, while the loan is in default provides that the Bank must send the notice." `isInfixOf`)

    it "reads the constants a wording names by their wording, to any depth" $ do
      out <- renderText
      out `shouldSatisfy`
        ("The Bank answers within the period of seven days for the Customer provides that the Bank must send the notice within the period of seven days for the Customer." `isInfixOf`)
      out `shouldSatisfy` ("The period of seven days for the Customer means 14." `isInfixOf`)

    it "reads a slot inside a cycle of wordings by name, so each of its constants has one wording" $ do
      out <- renderText
      out `shouldSatisfy`
        ("Red then second colour and blue then first colour and me, self reference provides that" `isInfixOf`)
      out `shouldSatisfy` ("Red then second colour means 1." `isInfixOf`)
      out `shouldSatisfy` ("Blue then first colour means 2." `isInfixOf`)
      out `shouldSatisfy` ("Me, self reference means 3." `isInfixOf`)

    it "reads the same words in a slot and after WITHIN" $ do
      out <- renderText
      out `shouldSatisfy`
        ("provides that the Customer must repay within red then second colour." `isInfixOf`)
      out `shouldSatisfy`
        ("provides that the Customer must repay within me, self reference." `isInfixOf`)
      Output code sout _ <- runL4 bin ["render", "--format", "json", renderConstantSlotFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("\"deadline\":\"within red then second colour\"" `isInfixOf`)
      sout `shouldSatisfy` ("\"deadline\":\"within me, self reference\"" `isInfixOf`)
      sout `shouldSatisfy` ("\"deadline\":\"within the period of seven days for the Customer\"" `isInfixOf`)
      Output code' sout' _ <- runL4 bin ["nlg", renderConstantSlotFixture]
      code' `shouldBe` ExitSuccess
      let nlgLines = lines (filter (/= '\r') sout')
      nlgLines `shouldSatisfy` ("red then second colour" `elem`)
      nlgLines `shouldSatisfy` ("me, self reference" `elem`)
      nlgLines `shouldSatisfy` ("the period of seven days for the Customer" `elem`)

    it "reads it in a sentence written after the head's input, and in the call of such a rule" $ do
      out <- renderText
      out `shouldSatisfy` ("The Customer has settled [amount] if amount is 0." `isInfixOf`)
      out `shouldSatisfy` ("(a) If the Customer has repaid the loan with 0: the Bank may send the notice;" `isInfixOf`)

    it "reads the same words in the JSON form" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "json", renderConstantSlotFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("\"sentence\":\"the Customer has repaid the loan\"" `isInfixOf`)
      sout `shouldSatisfy`
        ("\"sentence\":\"the Customer sends the notice within one day after dispatch, under the law of Singapore\"" `isInfixOf`)

    it "reads the same words in l4 nlg, at a positional call and at a call that names its argument" $ do
      Output code sout0 _ <- runL4 bin ["nlg", renderConstantSlotFixture]
      code `shouldBe` ExitSuccess
      let nlgLines = lines (filter (/= '\r') sout0)
      nlgLines `shouldSatisfy` ("the Customer has repaid the loan with 0" `elem`)
      nlgLines `shouldSatisfy` ("the Customer has settled 0" `elem`)
      nlgLines `shouldSatisfy` ("the Customer has repaid the loan where `balance` is 0" `elem`)

    it "reads it in the heading of a call that names its argument, in a rule's body" $ do
      out <- renderText
      out `shouldSatisfy` ("The loan check if the Customer has repaid the loan where balance is 0." `isInfixOf`)

    it "reads the wording of the document's language" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", "--lang", "he", renderConstantSlotHebrewFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy`
        ("\1492\1500\1511\1493\1495 \1492\1495\1494\1497\1512 \1488\1514 \1492\1492\1500\1493\1493\1488\1492 \1514\1493\1498 \1497\1493\1501 \1488\1495\1491" `isInfixOf`)
    it "reads it in the wording of an act and in a lead-in, in every form and in l4 nlg" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", renderConstantActFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy`
        ("the Customer must file the annual return within seven days. Once that is done, the Customer may pay what is due on the annual return (5)." `isInfixOf`)
      sout `shouldSatisfy` ("When seven days have passed, the Bank must file the annual return." `isInfixOf`)
      Output code' json _ <- runL4 bin ["render", "--format", "json", renderConstantActFixture]
      code' `shouldBe` ExitSuccess
      json `shouldSatisfy` ("\"action\":\"file the annual return\"" `isInfixOf`)
      json `shouldSatisfy` ("\"action\":\"pay what is due on the annual return (5)\"" `isInfixOf`)
      Output code'' said _ <- runL4 bin ["nlg", renderConstantActFixture]
      code'' `shouldBe` ExitSuccess
      let nlgLines = lines (filter (/= '\r') said)
      nlgLines `shouldSatisfy` any ("when seven days have passed, party the Bank must file the annual return" `isInfixOf`)
      nlgLines `shouldSatisfy` ("file the annual return" `elem`)

  describe "an @nlg on a rule head's input" $ do
    let nlgOf   = runL4 bin ["nlg", nlgHeadPlacementSource]
        renderOf = runL4 bin ["render", "--format", "text", nlgHeadPlacementSource]

    it "reaches l4 nlg at a POSITIONAL call site, whichever side of the input it sits" $ do
      Output code sout _ <- nlgOf
      code `shouldBe` ExitSuccess
      -- Trailing the head (row 5), under the input (row 7), the DECIDE spelling
      -- (row 8) and the two-input case (row 12). The argument sits in the
      -- sentence's slot — a heralded call in a directive reads as its sentence
      -- (`L4.Nlg.substituteNlgDirective`) — so these pin the sentence as the
      -- whole line, with nothing appended.
      sout `shouldSatisfy` ("row five saw 200\n" `isInfixOf`)
      sout `shouldSatisfy` ("row seven saw 200\n" `isInfixOf`)
      sout `shouldSatisfy` ("row eight saw 200\n" `isInfixOf`)
      sout `shouldSatisfy` ("row twelve saw 200 over 100\n" `isInfixOf`)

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
      sout `shouldSatisfy` ("row one saw 200\n" `isInfixOf`)
      sout `shouldSatisfy` ("row four saw 200\n" `isInfixOf`)
      sout `shouldSatisfy` ("row six saw 200\n" `isInfixOf`)
      sout `shouldSatisfy` ("row nine saw 200\n" `isInfixOf`)

    it "keeps a rule's OWN sentence when it also heralds itself (row 13)" $ do
      Output _ sout _ <- nlgOf
      -- The rule's own annotation is found first, so nothing is moved and the
      -- inner herald stays the input's gloss. An unconditional promotion would
      -- overwrite the outer one with the inner.
      sout `shouldSatisfy` ("row thirteen the rule saw 200\n" `isInfixOf`)
      sout `shouldSatisfy` ("row thirteen the input" `isInfixOf`)

    it "reads a herald on an AKA head as the rule's sentence at both call shapes (#978)" $ do
      Output _ nlgOut _ <- nlgOf
      Output _ renOut _ <- renderOf
      -- Row 10: the herald lands on the AKA's NAME. `L4.Nlg.decideNlg` now
      -- searches that position, so `l4 render` finds it and `l4 nlg` fills its
      -- slot; before, render lost it and nlg printed "row ten saw `amount`
      -- with 200". A call through the alias reads the same.
      nlgOut `shouldNotSatisfy` ("row ten saw `amount` with 200" `isInfixOf`)
      nlgOut `shouldSatisfy` ("row ten saw 200\nrow ten saw `amount` where `amount` is 200\nrow ten saw 200\n" `isInfixOf`)
      renOut `shouldSatisfy` ("Row ten saw [amount] if amount is more than 100." `isInfixOf`)
      -- Row 11: the herald above the head lands on the declaration. A `WITH`
      -- call used to print the bare name, "`row eleven` where ...".
      nlgOut `shouldSatisfy` ("row eleven saw 200\n" `isInfixOf`)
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
      nlgOut `shouldSatisfy` ("`row fourteen` with 200\n" `isInfixOf`)
      nlgOut `shouldSatisfy` ("`row fourteen` where the sum of money is 200" `isInfixOf`)
      nlgOut `shouldNotSatisfy` ("the sum of money with 200" `isInfixOf`)
      renOut `shouldNotSatisfy` (" if the sum of money" `isInfixOf`)
      renOut `shouldSatisfy` ("Row fourteen if amount is more than 100" `isInfixOf`)

    it "reads an own-line gloss under a GIVEN list's LAST input as that input's (rows 15-19)" $ do
      Output _ nlgOut _ <- nlgOf
      Output _ renOut _ <- renderOf
      -- Ruled 2026-10-02: indented past the GIVEN keyword, it describes the
      -- input above it, with a GIVETH next (row 15) or without (row 16), past
      -- TYPICALLY defaults (row 18), and under a section GIVEN (row 19). Before,
      -- row 15's was dropped, row 16's became the rule's sentence, and row 18's
      -- first landed on the second input.
      nlgOut `shouldSatisfy` ("`row fifteen` where `floor` is 100 and the sum of money is 200" `isInfixOf`)
      nlgOut `shouldSatisfy` ("`row sixteen` with 200\n`row sixteen` where the sum of money is 200" `isInfixOf`)
      nlgOut `shouldSatisfy` ("`row eighteen` where the floor is 100 and the sum of money is 200" `isInfixOf`)
      nlgOut `shouldSatisfy` ("`row nineteen` where the section's floor is 100" `isInfixOf`)
      -- Render describes each rule by its own body; only a section input's
      -- gloss shows up in it.
      renOut `shouldSatisfy` ("Row fifteen if amount is more than floor" `isInfixOf`)
      renOut `shouldSatisfy` ("Row sixteen if amount is more than 100" `isInfixOf`)
      renOut `shouldNotSatisfy` ("means the sum of money" `isInfixOf`)
      renOut `shouldSatisfy` ("Row eighteen if amount is more than floor" `isInfixOf`)
      renOut `shouldSatisfy` ("Row nineteen if amount is more than the section's floor" `isInfixOf`)

    -- doc/reference/syntax/nlg.md says of its placement table that "a
    -- change to any cell is a test failure". So the cells are read from the
    -- page: each row's `l4 render` cell, and both `l4 nlg` cells of rows 2 and
    -- 3, name what the output must show. Editing a cell turns this red, and so
    -- does a change to the output.
    it "matches the reference table's l4 render cell for every row, read from the page" $ do
      Output _ renOut _ <- renderOf
      Output _ nlgOut _ <- nlgOf
      table <- placementTable <$> readFile placementReadme
      map fst table `shouldBe` [1 .. 19]
      for_ table \(n, cells) -> case cells of
        [_shape, _placement, positional, withCall, render] -> do
          let word = numberWord n
              line = headOr "" [ l | l <- lines renOut, ("Row " <> word <> " ") `isInfixOf` l ]
          unless (renderCellHolds word render line) $
            expectationFailure ("row " <> show n <> ": the table's l4 render cell is "
              <> show render <> ", but l4 render printed " <> show line)
          when (n `elem` [2, 3]) $ do
            unless (positional == "sentence" && ("row " <> word <> " saw 200\n") `isInfixOf` nlgOut) $
              expectationFailure ("row " <> show n <> ": positional cell " <> show positional)
            unless (withCall == "sentence"
                    && ("row " <> word <> " saw `amount` where `amount` is 200") `isInfixOf` nlgOut) $
              expectationFailure ("row " <> show n <> ": WITH cell " <> show withCall)
        _ -> expectationFailure ("row " <> show n <> ": expected six cells, got " <> show cells)

    it "still reads one at the GIVEN keyword's column as the rule's sentence (row 17)" $ do
      Output _ nlgOut _ <- nlgOf
      Output _ renOut _ <- renderOf
      nlgOut `shouldSatisfy` ("row seventeen saw 200\n" `isInfixOf`)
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
          pure [ dropWhile (not . isAlpha) l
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
               , let row = dropWhile (not . isAlpha) l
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

    -- A permission continues with HENCE only if it is used in time, and with LEST if
    -- its deadline passes unused (smucclaw/l4-ide#1157): the old text said the duty
    -- under HENCE followed "whether or not that is done".
    it "says a permission's HENCE follows its use, and its LEST follows its lapse" $ do
      rowOf "A permission with a chain" >>= (`shouldSatisfy` ("(a) If that is done, the Landlord must repair the roof within 30." `isInfixOf`))
      rowOf "A permission with a chain" >>= (`shouldSatisfy` ("(b) Failing that, the Tenant must pay the rent within 7." `isInfixOf`))
      rowOf "A permission with a chain" >>= (`shouldNotSatisfy` ("Whether or not" `isInfixOf`))

    it "reads a day that exists as that day, and no other as a day" $ do
      rowOf "A real date" >>= (`shouldSatisfy` ("29 February 2024" `isInfixOf`))
      rowOf "A date that rolls over" >>= (`shouldNotSatisfy` ("29 February 2025" `isInfixOf`))

  -- Data.Time takes a month and a day as Ints, and an Integer converted to an Int
  -- wraps modulo 2^64: the month 2^64 + 3 is March to a check made afterwards.
  -- A date reads as a date only when its month and day are a month and a day.
  describe "a date written as literals needs a month and a day that exist" $ do
    it "reads a month or a day that wraps to a real one as the ordinary call, not as a date (`l4 nlg`)" $ do
      Output code sout _ <- runL4 bin ["nlg", dateLiteralWideFixture]
      code `shouldBe` ExitSuccess
      map (filter (/= '\r')) (lines sout) `shouldBe`
        [ "1 March 2020"
        , "the date 1/18446744073709551619/2020"
        , "the date 18446744073709551619/3/2020"
        , "the date 2020-18446744073709551619-1"
        , "the date 2020-3-18446744073709551619"
        , "`DATE_FROM_DMY` with 1, 18446744073709551619 and 2020"
        ]

    it "brackets the same dates in a mixfix slot as any call, and reads a real date as one thing (`l4 render`)" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", dateLiteralWideFixture]
      code `shouldBe` ExitSuccess
      let rows = map (filter (/= '\r')) (lines sout)
          rowOf heading = filter (heading `isInfixOf`) rows
      rowOf "Control date means" `shouldBe` ["2. Control date means 1 March 2020 shifted by 1."]
      rowOf "Month wraps means" `shouldBe` ["3. Month wraps means (the date 1/18,446,744,073,709,551,619/2020) shifted by 1."]
      rowOf "Day wraps means" `shouldBe` ["4. Day wraps means (the date 18,446,744,073,709,551,619/3/2020) shifted by 1."]
      rowOf "Month helper control means" `shouldBe` ["5. Month helper control means 17 January 2020 shifted by 1."]
      rowOf "Month helper day wraps means" `shouldBe` ["6. Month helper day wraps means (18,446,744,073,709,551,617 January 2020) shifted by 1."]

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

  -- unstable has five constructs main does not: a ledger write (RECORD, COMMIT)
  -- and read (RECALL), a lifecycle noun as a value (THE JOIN), a refusal
  -- (REFUSE), and #ASSERT REFUSED. The prose pass came from main, where its
  -- catch-alls sent them to the linearizer, which echoes keywords ("record
  -- balance is 100"). Each row is read whole.
  describe "l4 render of the constructs main does not have" $ do
    let rows = do
          Output code sout _ <- runL4 bin ["render", "--format", "text", renderUnstableConstructsFixture]
          code `shouldBe` ExitSuccess
          pure (map (filter (/= '\r')) (lines sout))
        hasRow r = (`shouldSatisfy` any (r `isSuffixOf`))

    it "says a refusal in the author's words, in a body and in a branch" $ do
      out <- rows
      hasRow "The old fee means the model refuses to answer: this schedule is not encoded for years before 2000." out
      hasRow "(b) Otherwise: the model refuses to answer: years before 2000 are not encoded." out

    it "reads a ledger write as the value it records, and where" $ do
      out <- rows
      hasRow "Store the balance means 100, recorded as balance." out
      hasRow "Commit the balance means 100, recorded as balance in the official record." out
      hasRow "Tell the landlord means 100, recorded as balance in landlord's record." out

    it "reads a ledger read as the value recorded there" $ do
      out <- rows
      hasRow "The stored balance means the value last recorded as balance, if any." out
      hasRow "The landlord's balance means the value last recorded as balance in landlord's record, if any." out
      hasRow "Every stored balance means every value recorded as balance, oldest first." out
      hasRow "The official balance means the value last recorded as balance in the official record, if any." out

    it "lays out a write with a HENCE as a step, then what follows it" $ do
      out <- rows
      hasRow "(i) paid is recorded as true; and" out
      hasRow "(ii) landlord must deliver within 20." out

    it "reads a lifecycle noun as the anchor of a deadline reads it" $ do
      out <- rows
      hasRow "(a) Once that is done, landlord must deliver within 0 of the join + 5." out

    it "echoes no keyword" $ do
      out <- rows
      out `shouldNotSatisfy` any (\l -> any (`isInfixOf` l) ["record balance", "recall ", "commit balance", " hence "])

    it "prints no directive, and l4 nlg reads #ASSERT REFUSED" $ do
      out <- rows
      out `shouldNotSatisfy` any ("must refuse" `isInfixOf`)
      Output code sout _ <- runL4 bin ["nlg", renderUnstableConstructsFixture]
      code `shouldBe` ExitSuccess
      lines (filter (/= '\r') sout) `shouldSatisfy` (("the following must refuse: `the fee in year` with 1999" `elem`))

  -- A rule's @nlg that ends in a comma or a colon leads the clauses of its rule: the
  -- renderer does not take it for a subject and add "provides that" (smucclaw/l4-ide#1144).
  describe "a rule's @nlg that is a lead-in" $ do
    let renderOf fmt = runL4 bin ["render", "--format", fmt, renderLeadInFixture]

    it "leads the list of a rule as written, with no connector" $ do
      Output code sout _ <- renderOf "text"
      code `shouldBe` ExitSuccess
      let out = filter (/= '\r') sout
      out `shouldSatisfy` (unlines
        [ "1. When the loan ends,"
        , "    (a) Lender must return the deposit; and"
        , "    (b) Lender may keep a copy." ] `isInfixOf`)
      out `shouldSatisfy` (not . ("When the loan ends, provides that" `isInfixOf`))

    it "needs no further colon after one that ends it" $ do
      Output _ sout _ <- renderOf "text"
      let out = filter (/= '\r') sout
      out `shouldSatisfy` (unlines ["2. At the end of the loan:", "    (a) Borrower must return the deposit; and"] `isInfixOf`)

    it "runs a lead-in straight into one obligation" $ do
      Output _ sout _ <- renderOf "text"
      let out = filter (/= '\r') sout
      out `shouldSatisfy` (unlines ["4. When the loan ends, Lender must return the deposit within 14:"] `isInfixOf`)

    it "reads an @nlg that ends any other way as a sentence, as before" $ do
      Output _ sout _ <- renderOf "text"
      let out = filter (/= '\r') sout
      out `shouldSatisfy` (unlines ["3. The lender's duties at the end of the loan provides that:"] `isInfixOf`)

    it "leaves the connector of a lead-in empty in the JSON form, and keeps the sentence" $ do
      Output _ sout _ <- renderOf "json"
      sout `shouldSatisfy` ("\"connector\":\"\",\"heading\":\"the duties\"" `isInfixOf`)
      sout `shouldSatisfy` ("\"sentence\":\"When the loan ends,\"" `isInfixOf`)
      sout `shouldSatisfy` ("\"connector\":\"provides that\",\"heading\":\"the duties as a sentence\"" `isInfixOf`)

    it "reads the same in Akoma Ntoso" $ do
      Output _ sout _ <- renderOf "akn"
      sout `shouldSatisfy` ("<heading>When the loan ends,</heading><content><blockList>" `isInfixOf`)

    it "still renders a document whose language is Hebrew" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", "--lang", "he", renderLeadInFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("1. When the loan ends,\n" `isInfixOf`) . filter (/= '\r')

    it "prints the lead-in with the clauses it leads in l4 nlg" $ do
      Output code sout _ <- runL4 bin ["nlg", renderLeadInFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("When the loan ends, party `Lender` must `return the deposit`" `isInfixOf`)
      sout `shouldSatisfy` (" and party `Lender` may `keep a copy`" `isInfixOf`)

    -- A call is a part of a sentence, and the lead-in is the words that lead the
    -- clauses of its own rule, so a call reads as the name of the rule it calls.
    it "reads a call to a lead-in rule as the rule's name, in a clause of another rule" $ do
      Output _ sout _ <- renderOf "text"
      let out = filter (/= '\r') sout
      out `shouldSatisfy` (unlines
        [ "5. The whole agreement provides that:"
        , "    (a) the duties; and"
        , "    (b) Borrower must pay the fee." ] `isInfixOf`)
      out `shouldSatisfy` (unlines
        [ "6. Under this agreement:"
        , "    (a) the duties; and"
        , "    (b) Borrower must pay the fee." ] `isInfixOf`)
      out `shouldSatisfy` (not . ("loan ends,;" `isInfixOf`))

    it "reads a call to a lead-in rule as the rule's name in the JSON form and in Akoma Ntoso" $ do
      Output _ jout _ <- renderOf "json"
      jout `shouldSatisfy` ("\"clauses\":[{\"$type\":\"leaf\",\"text\":\"`the duties`\"}" `isInfixOf`)
      jout `shouldSatisfy` (not . ("\"text\":\"When the loan ends,\"" `isInfixOf`))
      Output _ aout _ <- renderOf "akn"
      aout `shouldSatisfy` ("<item><p>the duties; and</p></item>" `isInfixOf`)

    it "reads a call that is a part of a larger expression as the rule's name in l4 nlg" $ do
      Output _ sout _ <- runL4 bin ["nlg", renderLeadInFixture]
      let out = lines (filter (/= '\r') sout)
      out `shouldSatisfy` ("`the duties` and party `Borrower` must `pay the fee` has " `elem`)
      out `shouldSatisfy` ("Under this agreement: `the duties` and party `Borrower` must `pay the fee` has " `elem`)

    -- A rule that gives a DEONTIC is a contract to its author whatever the shape of
    -- its body, and the lead-in leads the branches as they are.
    it "leads an IF, or a CONSIDER, over a rule that gives a DEONTIC" $ do
      Output _ sout _ <- renderOf "text"
      let out = filter (/= '\r') sout
      -- Only that the IF is led: how its arm that owes nothing is read is another
      -- change's business (smucclaw/l4-ide#1165).
      out `shouldSatisfy` ("7. When the loan ends," `isInfixOf`)
      Output _ jout _ <- renderOf "json"
      jout `shouldSatisfy` ("\"connector\":\"\",\"heading\":\"the conditional duties\"" `isInfixOf`)
      out `shouldSatisfy` (unlines
        [ "8. When the loan ends, depending on the party:"
        , "    (a) If the party is Lender: Lender must return the deposit;"
        , "    (b) If the party is Borrower: Borrower must pay the fee." ] `isInfixOf`)
      out `shouldSatisfy` (not . ("When the loan ends, is" `isInfixOf`))

    it "reads a call to a lead-in rule that has an input as its name and the input" $ do
      Output _ sout _ <- renderOf "text"
      let out = filter (/= '\r') sout
      out `shouldSatisfy` ("    (a) the duties of a payer for Borrower; and\n" `isInfixOf`)
      out `shouldSatisfy` (not . ("payer defaults, with" `isInfixOf`))

    it "reads a lead-in rule that calls itself from its clauses, and the call as its name" $ do
      Output _ sout _ <- renderOf "text"
      let out = filter (/= '\r') sout
      out `shouldSatisfy` ("9. Every month, Borrower must pay the fee within 30. Once that is done, the repeating duty.\n" `isInfixOf`)

    it "reads a lead-in rule that is imported as it reads in its own module" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", "--include-imports", renderLeadInImporterFixture]
      code `shouldBe` ExitSuccess
      let out = filter (/= '\r') sout
      out `shouldSatisfy` ("    (a) the duties; and\n" `isInfixOf`)
      out `shouldSatisfy` (unlines
        [ "1. When the loan ends,"
        , "    (a) Lender must return the deposit; and"
        , "    (b) Lender may keep a copy." ] `isInfixOf`)
      out `shouldSatisfy` (not . ("loan ends,." `isInfixOf`))

    it "prints a lead-in over an IF with its clauses in l4 nlg" $ do
      Output _ sout _ <- runL4 bin ["nlg", renderLeadInFixture]
      sout `shouldSatisfy` ("When the loan is late, if The loan is overdue, then party `Borrower`" `isInfixOf`)

    it "does not lead a rule that is not a contract, and a call to it reads its words" $ do
      Output _ jout _ <- renderOf "json"
      jout `shouldSatisfy` ("\"connector\":\"if\",\"heading\":\"overdue\"" `isInfixOf`)
      Output _ sout _ <- renderOf "text"
      sout `shouldSatisfy` ("(a) If The loan is overdue" `isInfixOf`)
      sout `shouldSatisfy` (not . ("(a) If overdue" `isInfixOf`))

  -- An action that is an input of the rule is whatever action is passed in.
  -- Read as a noun after "must" it is not a sentence ("the party must the
  -- action"), so it takes a verb (assumed, not ruled, 2026-11-01).
  describe "l4 render of an obligation whose action is an input" $
    it "says the party must perform that action" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", regulativeActionParamSource]
      code `shouldBe` ExitSuccess
      let out = map (filter (/= '\r')) (lines sout)
      out `shouldSatisfy` any ("the party must perform the action within 30." `isInfixOf`)
      out `shouldNotSatisfy` any ("must the action" `isInfixOf`)

  -- An EVERY that is an operand of RAND or ROR is laid out like any other
  -- operand: a lettered list, "; and" before the last entry of a RAND and
  -- "; or" before the last entry of a ROR. doc/reference/regulative/EVERY.md
  -- states it, and states that the join line is not rendered.
  describe "l4 render of an EVERY under RAND and ROR" $ do
    let rows = do
          Output code sout _ <- runL4 bin ["render", "--format", "text", everyRandSource]
          code `shouldBe` ExitSuccess
          pure (map (filter (/= '\r')) (lines sout))

    it "lists the operands, joined by and, or by or" $ do
      out <- rows
      out `shouldSatisfy` any ("(a) every Tenant t must Sign (t) within 14. Failing that, the obligation is breached; and" `isSuffixOf`)
      out `shouldSatisfy` any ("(a) every Tenant t must Sign (t) within 14; or" `isSuffixOf`)
      out `shouldSatisfy` any ("(b) every Tenant t who t is Tenant with Alice must Sign (t) within 7." `isSuffixOf`)

    it "echoes no keyword of the join line" $ do
      out <- rows
      out `shouldNotSatisfy` any (\l -> any (`isInfixOf` l) ["once all", "ONCE", "hence", "FULFILLED", "lest"])
  -- The @nlg on an act's constructor is the wording of the act in the rule's text, as
  -- the one on a party's constructor is the party's (smucclaw/l4-ide#1152).
  describe "an act's @nlg on its constructor" $ do
    let renderOf fmt = runL4 bin ["render", "--format", fmt, renderActWordingFixture]

    it "is the action of the rule in the text" $ do
      Output code sout _ <- renderOf "text"
      code `shouldBe` ExitSuccess
      let out = filter (/= '\r') sout
      out `shouldSatisfy` ("(a) Lender must defend the claim at its own cost;" `isInfixOf`)

    it "leaves an act with no wording as it was" $ do
      Output _ sout _ <- renderOf "text"
      let out = filter (/= '\r') sout
      out `shouldSatisfy` ("(b) Lender must pay the damages;" `isInfixOf`)
      out `shouldSatisfy` ("(d) Borrower must send a reminder (3)." `isInfixOf`)

    it "replaces the name of an act that has fields, and the fields still follow in brackets" $ do
      Output _ sout _ <- renderOf "text"
      let out = filter (/= '\r') sout
      out `shouldSatisfy` ("(c) Borrower must give written notice (7); and" `isInfixOf`)

    it "is the action in the JSON form and in Akoma Ntoso" $ do
      Output _ json _ <- renderOf "json"
      json `shouldSatisfy` ("\"action\":\"defend the claim at its own cost\"" `isInfixOf`)
      json `shouldSatisfy` ("\"action\":\"give written notice (7)\"" `isInfixOf`)
      Output _ akn _ <- renderOf "akn"
      akn `shouldSatisfy` ("<p>Lender must defend the claim at its own cost;</p>" `isInfixOf`)

    it "leaves a function that returns an act as it was" $ do
      Output _ sout _ <- renderOf "text"
      let out = filter (/= '\r') sout
      out `shouldSatisfy` ("(a) Lender must defend, with its own wording;" `isInfixOf`)
      out `shouldSatisfy` ("(b) Lender must the plain defence." `isInfixOf`)

    it "is read in l4 nlg, as before" $ do
      Output code sout _ <- runL4 bin ["nlg", renderActWordingFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("party `Lender` must defend the claim at its own cost" `isInfixOf`)

    it "reads the wording of the language asked for, and renders a module with Hebrew wording" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", "--lang", "he", renderActWordingFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` (not . ("defend the claim at its own cost" `isInfixOf`))
      sout `shouldSatisfy` ("pay the damages" `isInfixOf`)
      -- The obligation's own line: the two functions that return the act already read
      -- the wording in Hebrew before an obligation did, so the string alone would not
      -- tell.
      sout `shouldSatisfy` ("(a) Lender \1495\1497\1497\1489 \1500\1492\1490\1503 \1506\1500 \1492\1514\1489\1497\1506\1492 \1506\1500 \1495\1513\1489\1493\1504\1493;" `isInfixOf`)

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
      out `shouldSatisfy` ("The following are supplied for each case:\n\n1. The person is a hotel (yes or no)." `isInfixOf`)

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

  -- An input that is a yes-or-no question reads as its wording where it is the
  -- condition of an IF or a BRANCH (smucclaw/l4-ide#1143).
  describe "an input's @nlg wording read as a condition" $ do
    let renderText = do
          Output code sout _ <- runL4 bin ["render", "--format", "text", renderConditionGlossFixture]
          code `shouldBe` ExitSuccess
          pure (filter (/= '\r') sout)

    it "reads the wording as the condition of an IF, with the constants it names read by theirs" $ do
      out <- renderText
      out `shouldSatisfy`
        ("The statement duty is: if the Customer has asked for a statement, the Bank must send a statement." `isInfixOf`)

    it "reads the wording as the condition of a BRANCH, and an input with none by its name" $ do
      out <- renderText
      out `shouldSatisfy` ("(a) If the account is overdue: the Bank must send a reminder;" `isInfixOf`)
      out `shouldSatisfy` ("(b) Otherwise, if minor: the Bank may send a statement." `isInfixOf`)

    it "brackets each wording an AND joins, and a denied one inside its denial" $ do
      out <- renderText
      out `shouldSatisfy`
        ("3. The secured duty is: if (the loan is secured) and (it is not the case that (the loan has been repaid)), the Bank may send a reminder." `isInfixOf`)

    it "reads inputs that share a wording by their names, so no condition contradicts itself" $ do
      out <- renderText
      out `shouldSatisfy`
        ("9. The twin duty is: if first and second is false, the Bank must send a statement." `isInfixOf`)

    it "reads a condition in a line, as in a formula, with each wording in brackets" $ do
      out <- renderText
      out `shouldSatisfy`
        ("12. The fee equals amount + (if (the Customer is abroad or unwell) and (the Bank has agreed) then 1 else 2)." `isInfixOf`)

    it "brackets the wordings under a denied AND, in text, JSON and Hebrew" $ do
      out <- renderText
      out `shouldSatisfy`
        ("11. The neither duty is: if it is not the case that both (the Customer is abroad or unwell) and (the Bank has agreed), the Bank must send a reminder." `isInfixOf`)
      Output code sout _ <- runL4 bin ["render", "--format", "json", renderConditionGlossFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("\"condition\":\"it is not the case that both (the Customer is abroad or unwell) and (the Bank has agreed)\"" `isInfixOf`)
      Output code2 he _ <- runL4 bin ["render", "--format", "text", "--lang", "he", renderConditionGlossFixture]
      code2 `shouldBe` ExitSuccess
      -- "if not both (…) and (…)", in the language of the document
      he `shouldSatisfy` ("\1488\1501 \1500\1488 \1502\1514\1511\1497\1497\1502\1497\1501 \1513\1504\1497\1492\1501: (" `isInfixOf`)

    it "reads a section's inputs apart from each other, with the constants they name" $ do
      out <- renderText
      out `shouldSatisfy`
        ("1. The shared duty is: if paid and settled is false and (the rent is waived after one month), the Bank must send a reminder." `isInfixOf`)
      out `shouldSatisfy` ("The rent is waived after one month (yes or no)." `isInfixOf`)

    it "reads the wording in a PROVIDED, on its own and in a list of conditions" $ do
      out <- renderText
      out `shouldSatisfy`
        ("(a) If the Customer has asked for a statement: the Bank must send a statement, provided that the payment is late;" `isInfixOf`)
      out `shouldSatisfy` ("(1) the payment is late; and" `isInfixOf`)
      out `shouldSatisfy` ("(2) minor." `isInfixOf`)
      Output code sout _ <- runL4 bin ["render", "--format", "json", renderConditionGlossFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("\"provided\":{\"$type\":\"leaf\",\"text\":\"the payment is late\"}" `isInfixOf`)
      Output code' akn _ <- runL4 bin ["render", "--format", "akn", renderConditionGlossFixture]
      code' `shouldBe` ExitSuccess
      akn `shouldSatisfy` ("the Bank must send a statement, provided that the payment is late;" `isInfixOf`)

    it "leaves an input that is not a condition, and a rule's result, as they were" $ do
      out <- renderText
      out `shouldSatisfy` ("(a) amount is more than 100; and" `isInfixOf`)
      out `shouldSatisfy` ("(b) secured." `isInfixOf`)
      out `shouldSatisfy` ("The flag duty is: if the flag has been raised with [flag], the Bank may send a reminder." `isInfixOf`)

    it "reads it in a rule whose words are a lead-in" $ do
      out <- renderText
      out `shouldSatisfy`
        ("When the loan ends, if the Customer has asked for a statement, the Bank must send a statement, provided that the Customer has asked for a statement." `isInfixOf`)

    it "says the same in the JSON form" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "json", renderConditionGlossFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("\"condition\":\"the Customer has asked for a statement\"" `isInfixOf`)
      sout `shouldSatisfy` ("\"condition\":\"minor\"" `isInfixOf`)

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
      [ dropWhile (not . isAlpha) l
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

  -- `%_name%` says that an input is left out of the sentence on purpose, so a
  -- call does not add it after the sentence (smucclaw/l4-ide#1149).
  describe "a sentence that leaves an input out with %_name%" $ do
    let renderText = do
          Output code sout _ <- runL4 bin ["render", "--format", "text", renderOmitInputFixture]
          code `shouldBe` ExitSuccess
          pure (filter (/= '\r') sout)

    it "does not add the inputs it leaves out after the sentence, in a condition and in a party" $ do
      out <- renderText
      out `shouldSatisfy`
        ("The deposit rule is: if the inventory has been signed, the party holding the deposit must return the deposit, provided that the tenancy has ended cleanly." `isInfixOf`)
      out `shouldSatisfy` (not . ("with [k]" `isInfixOf`))

    it "leaves out an input whose name has spaces, with the underscore inside the backticks" $ do
      out <- renderText
      out `shouldSatisfy` ("2. The tenancy has ended cleanly if:" `isInfixOf`)
      out `shouldSatisfy` (not . ("keys returned]" `isInfixOf`))

    it "never prints the marker of a rule under WHERE, or of a section's input" $ do
      out <- renderText
      out `shouldSatisfy` ("12. Outer mark if the inner test holds past one month with b." `isInfixOf`)
      out `shouldSatisfy` ("1. The deposit is settled if paid." `isInfixOf`)
      out `shouldSatisfy` (not . ("%_y%" `isInfixOf`))
      out `shouldSatisfy` (not . ("%_paid% if paid" `isInfixOf`))
      Output code sout serr <- runL4 bin ["check", renderOmitInputFixture]
      code `shouldBe` ExitSuccess
      let said = sout <> serr
      -- A rule outside the section has no input `paid` to leave out.
      said `shouldSatisfy` ("the rule has no input `paid`, so it prints as written" `isInfixOf`)
      said `shouldSatisfy` (not . ("no input `y`," `isInfixOf`))
      Output code2 nlgOut _ <- runL4 bin ["nlg", renderOmitInputFixture]
      code2 `shouldBe` ExitSuccess
      lines (filter (/= '\r') nlgOut) `shouldSatisfy` ("the deposit is settled where `paid` is `TRUE`" `elem`)
      lines (filter (/= '\r') nlgOut) `shouldSatisfy`
        ("the balance `n` is cleared where `n` is 2 and `paid` is `TRUE`" `elem`)

    it "still adds an input that has neither a slot nor a marker, and joins the spaces round a marker" $ do
      out <- renderText
      out `shouldSatisfy` ("7. Count check if [a] is counted with [c]." `isInfixOf`)
      out `shouldSatisfy` ("9. Work check if the work, as agreed, is done." `isInfixOf`)

    it "leaves a marker that names no input as the author wrote it, and warns" $ do
      out <- renderText
      out `shouldSatisfy` ("%_other%" `isInfixOf`)
      out `shouldSatisfy` ("%_kk%" `isInfixOf`)
      Output code sout serr <- runL4 bin ["check", renderOmitInputFixture]
      code `shouldBe` ExitSuccess
      let said = sout <> serr
      said `shouldSatisfy` ("lint/nlg-omits-no-input" `isInfixOf`)
      said `shouldSatisfy` ("the rule has no input `kk`, so it prints as written" `isInfixOf`)
      said `shouldSatisfy` ("the rule has no input `other`, so it prints as written" `isInfixOf`)
      -- Not for a marker that names an input, and not for an input that is
      -- itself called `_hidden`.
      said `shouldSatisfy` (not . ("no input `k`," `isInfixOf`))
      said `shouldSatisfy` (not . ("no input `hidden`," `isInfixOf`))
      said `shouldSatisfy` (not . ("no input `i`," `isInfixOf`))

    it "says the same in the JSON form" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "json", renderOmitInputFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("\"condition\":\"the inventory has been signed\"" `isInfixOf`)
      sout `shouldSatisfy` ("\"party\":\"the party holding the deposit\"" `isInfixOf`)

    it "says the same in l4 nlg, at a positional call and at a WITH call" $ do
      Output code sout0 _ <- runL4 bin ["nlg", renderOmitInputFixture]
      code `shouldBe` ExitSuccess
      let nlgLines = lines (filter (/= '\r') sout0)
      nlgLines `shouldSatisfy` ("the tenancy has ended cleanly" `elem`)
      nlgLines `shouldSatisfy` ("3 is counted with 1" `elem`)
      nlgLines `shouldSatisfy`
        ("the tenancy has ended cleanly where `keys returned` is `TRUE` and `rent paid` is `FALSE`" `elem`)
      nlgLines `shouldSatisfy` ("`a` is counted where `a` is 3, `b` is 2 and `c` is 1" `elem`)

    it "reads a slot of an input that is itself called _hidden as an ordinary slot" $ do
      Output code sout0 _ <- runL4 bin ["nlg", renderOmitInputFixture]
      code `shouldBe` ExitSuccess
      let nlgLines = lines (filter (/= '\r') sout0)
      nlgLines `shouldSatisfy` ("the first is 1 and the second is 2" `elem`)
      nlgLines `shouldSatisfy`
        ("the first is `_hidden` and the second is `shown` where `_hidden` is 1 and `shown` is 2" `elem`)

    it "reads the marker of the document's language" $ do
      Output code sout _ <- runL4 bin ["render", "--format", "text", "--lang", "he", renderOmitInputHebrewFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy`
        ("\1492\1495\1493\1494\1492 \1492\1505\1514\1497\1497\1501 \1499\1492\1500\1499\1492 \1488\1501:" `isInfixOf`)

  describe "two different things in one rule that would read the same" $ do
    let renderText = do
          Output code sout _ <- runL4 bin ["render", "--format", "text", renderAlikeFixture]
          code `shouldBe` ExitSuccess
          pure (filter (/= '\r') sout)
        signed who = "the inventory has been signed with " <> who
        notSigned who = "(it is not the case that " <> signed who <> ")"

    it "leaves the input out where one call is written twice" $ do
      out <- renderText
      out `shouldSatisfy`
        ("The repeat duty is: if the inventory has been signed, if the inventory has been signed, Landlord must send a notice." `isInfixOf`)

    it "reads JUST of a call or of a constant as the thing itself, not as a second one" $ do
      out <- renderText
      out `shouldSatisfy` ("The signature if any means the inventory has been signed." `isInfixOf`)
      out `shouldSatisfy` ("The fee if any means the fee." `isInfixOf`)

    it "tells a call from the call inside it that it does not print" $ do
      out <- renderText
      out `shouldSatisfy`
        ("The renewal duty is: if the lease is renewed with true and (it is not the case that the lease is renewed with the lease is renewed with true)," `isInfixOf`)

    it "gives two calls their left-out inputs back, in one condition, in two branches and in JSON" $ do
      out <- renderText
      out `shouldSatisfy`
        (("The two signatures duty is: if " <> signed "Landlord" <> " and " <> notSigned "Tenant" <> ", Landlord must return the deposit.") `isInfixOf`)
      out `shouldSatisfy` (("(a) If " <> signed "Landlord" <> ": Landlord must return the deposit;") `isInfixOf`)
      out `shouldSatisfy` (("(b) Otherwise, if " <> signed "Tenant" <> ": Landlord must send a notice.") `isInfixOf`)
      Output code sout _ <- runL4 bin ["render", "--format", "json", renderAlikeFixture]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` (("\"condition\":\"" <> signed "`Tenant`" <> "\"") `isInfixOf`)

    it "reads by their names two rules that have one sentence and are given one input" $ do
      out <- renderText
      out `shouldSatisfy`
        ("The two helpers duty is: if signed by Landlord and (it is not the case that countersigned by Landlord), Landlord must return the deposit." `isInfixOf`)

    it "gives a call its input back beside a call that names it" $ do
      out <- renderText
      out `shouldSatisfy`
        (("The named call duty is: if the inventory has been signed where who is Landlord and " <> notSigned "Tenant" <> ",") `isInfixOf`)

    it "reads an input by its name beside a call or an input worded as it is, but for case and a full stop" $ do
      out <- renderText
      out `shouldSatisfy`
        (("The input and call duty is: if kept and " <> notSigned "Tenant" <> ",") `isInfixOf`)
      out `shouldSatisfy` ("The full stop duty is: if early and late is false," `isInfixOf`)

    it "reads by their names two fields, and two constants, that have one wording" $ do
      out <- renderText
      out `shouldSatisfy`
        ("The fee duty is: if paid, for the fee a and (it is not the case that paid, for the fee b) and n is first fee and n is not second fee," `isInfixOf`)

    it "lists a section's input by its name where a rule reads it so" $ do
      out <- renderText
      out `shouldSatisfy`
        (("The keys duty is: if keys back and (the meter has been read) and " <> notSigned "Tenant" <> ",") `isInfixOf`)
      out `shouldSatisfy` ("1. Keys back (yes or no)." `isInfixOf`)
      out `shouldSatisfy` ("2. The meter has been read (yes or no)." `isInfixOf`)

    it "does the same for the calls of one line in l4 nlg" $ do
      Output code sout _ <- runL4 bin ["nlg", renderAlikeFixture]
      code `shouldBe` ExitSuccess
      map (filter (/= '\r')) (lines sout) `shouldBe`
        [ "the inventory has been signed with `Landlord` and not the inventory has been signed with `Tenant`"
        , "the inventory has been signed and not the inventory has been signed"
        , "`JUST` with the inventory has been signed"
        ]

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
      mOut <- runL4Within 60 bin ["render", "--format", "text", renderDeepNesting]
      case mOut of
        Nothing -> expectationFailure "l4 render did not finish in 60 s"
        Just (Output code sout _) -> do
          code `shouldBe` ExitSuccess
          sout `shouldSatisfy` ("[p] is shown" `isInfixOf`)

  -- legalese/l4-ide#804 brackets a call that ends with a condition, in a slot
  -- the sentence goes on after, and an operand that is prose. On unstable a
  -- mixfix hole already brackets whatever does not read as one thing, in any
  -- hole. unstable's ledger write, ledger read and refusal end in a clause of
  -- their own, so they take both brackets. Each pair below records or returns
  -- different values.
  describe "l4 render and nlg where #804 meets unstable" $ do
    let renderRows = do
          Output code sout _ <- runL4 bin ["render", "--format", "text", renderHoleAndClause]
          code `shouldBe` ExitSuccess
          pure (map (filter (/= '\r')) (lines sout))
        hasRow r = renderRows >>= (`shouldSatisfy` any (r `isInfixOf`))

    -- #804's slot brackets made "[p] beats (q and r) is shown" the reading of
    -- both rules below, until a mixfix call that ends with a hole was taken to
    -- end as the argument there does.
    it "brackets a mixfix call whose last hole would run on, in a slot the sentence goes on after" $ do
      hasRow "Beats then shown means ([p] beats (q and r)) is shown."
      hasRow "Shown in a hole means [p] beats (q and r) is shown."

    -- A stated limit (nlg.md): a call with one argument reads as one thing in a
    -- hole, so these two still read alike.
    it "leaves a call with one argument in a hole as it was" $ do
      hasRow "One means ([x] beats fb of q and r) is shown."
      hasRow "Two means ([x] beats fb of q and r) is shown."

    it "brackets a mixfix call that is an operand of arithmetic" $ do
      hasRow "Sum then reduced equals price + ([discount] reduced by [rebate])."
      hasRow "Reduced then sum means (price + discount) reduced by [rebate]."

    it "brackets a ledger write, a ledger read and a refusal that would run on" $ do
      hasRow "Record then minus equals (100, recorded as balance) − 3."
      hasRow "Record of a minus means 100 − 3, recorded as balance."
      hasRow "Refuse then minus equals (the model refuses to answer: not yet) − 3."
      hasRow "Record doubled means (100, recorded as balance) doubled."
      hasRow "Record of a double means 100 doubled, recorded as balance."
      hasRow "Refuse doubled means (the model refuses to answer: not yet) doubled."
      hasRow "Every recall due if (the sum of every value recorded as balance, oldest first) is due."

    it "brackets a ledger write and a refusal in l4 nlg the same way" $ do
      Output code sout _ <- runL4 bin ["nlg", renderHoleAndClause]
      code `shouldBe` ExitSuccess
      map (filter (/= '\r')) (lines sout) `shouldBe`
        [ "(record balance is 100) minus 3"
        , "record balance is 100 minus 3"
        , "(record balance is 100) doubled"
        , "record balance is 100 doubled"
        , "(the model refuses to answer: not yet) minus 3"
        , "(the model refuses to answer: not yet) doubled"
        ]

  -- A ledger write reads "V, recorded as C": its value comes first, and no word
  -- of its own opens it, so ", recorded as C" can attach to the words before the
  -- value. So it is bracketed wherever it is part of something larger: a call's
  -- argument, a sentence's slot in any position, a comparison, an operand of OR,
  -- a branch, a list's element. Each pair records a different value; before,
  -- both rules of each pair read the same.
  describe "l4 render brackets a ledger write given to something larger" $ do
    let renderRows = do
          Output code sout _ <- runL4 bin ["render", "--format", "text", renderLedgerWriteOperand]
          code `shouldBe` ExitSuccess
          pure (map (filter (/= '\r')) (lines sout))
        hasRow r = renderRows >>= (`shouldSatisfy` any (r `isInfixOf`))

    it "brackets a write given to a call with no sentence, in any argument" $ do
      hasRow "Call of a record means plain1 of (100, recorded as balance)."
      hasRow "Record of a call means plain1 of 100, recorded as balance."
      hasRow "Second argument record means plain2 for 100 and (3, recorded as balance)."
      hasRow "Record of two arguments means plain2 for 100 and 3, recorded as balance."
      hasRow "First argument record means plain2 for (100, recorded as balance) and 3."
      hasRow "Preposition of a record means minimum of 3 and (100, recorded as balance)."
      hasRow "Record of a preposition means minimum of 3 and 100, recorded as balance."
      hasRow "Condition of a record means fb for (p, recorded as flag)."
      hasRow "Record of a condition means fb for p, recorded as flag."

    it "brackets a write in a sentence's slot that nothing follows" $ do
      hasRow "Sentence of a record means pay (100, recorded as balance)."
      hasRow "Record of a sentence means pay 100, recorded as balance."
      hasRow "Bare of a record means (100, recorded as balance)."
      hasRow "Record of a bare means 100, recorded as balance."

    it "brackets a write that is compared" $ do
      hasRow "Compare to a record if p is (true, recorded as flag)."
      hasRow "Record of a comparison means p is true, recorded as flag."

    it "brackets a write anywhere else inside something larger" $ do
      hasRow "Or of a record means (p or (q, recorded as flag)) is shown."
      hasRow "Record of an or means (p or q, recorded as flag) is shown."
      hasRow "Branch of a record means total of list of if c then 1 else (3, recorded as balance)."
      hasRow "Record of a branch means total of list of (if c then 1 else 3, recorded as balance)."
      hasRow "Element of a record means total of list of 1 and (2, recorded as balance)."
      hasRow "Record of a list means total of list of 1 and 2, recorded as balance."

    it "leaves a write on its own as it was, and keeps the brackets on a list's item" $ do
      hasRow "A write alone means 100, recorded as balance."
      hasRow "    (b) (true, recorded as flag)."

    it "gives a write one pair of brackets inside a wrapper that brackets its argument" $ do
      hasRow "Abs of a record means abs(4, recorded as balance)."
      hasRow "must Pay (3, recorded as balance) within 14."
      renderRows >>= (`shouldSatisfy` all (not . ("((" `isInfixOf`)))

  -- `l4 explore --by NAME [--goal P]`: what one party can bring about, on
  -- the graph drawn. Each row is a case of the Cure Rulings bench (C1 to C3
  -- and NL6), with the answer the card's own words give, written before the
  -- run: the porch light that the others switch for ever (a circle the party
  -- cannot be stopped on), a lock that opens only when a deadline passes, a
  -- fine paid for a lock, a rent paid again and again (not settled), a breach
  -- that names nobody.
  describe "l4 explore --by says what a party can bring about" $ do
    let cureDir = fixtureDir </> "explore-cure"
        classOf out = case [ takeWhile (/= ':') (drop 2 l) | l <- lines (filter (/= '\r') out)
                           , any (`isPrefixOf` drop 2 l) ["UNILATERAL:", "NEEDS COOPERATION:", "OUT OF REACH:", "unknown:"]
                           , "  " `isPrefixOf` l ] of
          (c : _) -> c
          [] -> "(no answer)"
        answerOf file args = do
          Output _ sout _ <- runL4 bin (["explore", cureDir </> file] <> args)
          pure sout
        row what file args want rests = it what do
          sout <- answerOf file args
          classOf sout `shouldBe` want
          ("The win rests on another's breach" `isInfixOf` sout) `shouldBe` rests
        repairMade = ["--goal", "the repair was made"]
    -- day 0, from the outset
    -- the porch graphs are complete only with --chains: without it the ties
    -- through chains of the lessor's acts are untried, and the answer turns on
    -- them (the next block)
    row "porch: the lessee alone can make the repair, whatever the lessor does with the light" "porch.l4"
      (["--contract", "lease", "--chains", "--by", "Lessee"] <> repairMade) "UNILATERAL" False
    row "porch, one toggle button: the same" "porch-one-act.l4"
      (["--contract", "lease", "--chains", "--by", "Lessee"] <> repairMade) "UNILATERAL" False
    row "porch, switched on and off a finite number of times: the same" "porch-once.l4"
      (["--contract", "lease", "--by", "Lessee"] <> repairMade) "UNILATERAL" False
    row "porch: the lessee is never blamed, whatever the lessor does with the light (the default goal)" "porch.l4"
      ["--contract", "lease", "--chains", "--by", "Lessee"] "UNILATERAL" False
    row "porch: the lessor cannot make the repair, and needs the lessee to" "porch.l4"
      (["--contract", "lease", "--chains", "--by", "Lessor"] <> repairMade) "NEEDS COOPERATION" False
    row "lease: the repair needs access, which only the lessor can grant" "lease.l4"
      (["--contract", "lease", "--by", "Lessee"] <> repairMade) "NEEDS COOPERATION" False
    row "lease with a deposit and a lock: still needs the lessor" "lease4.l4"
      (["--contract", "lease", "--by", "Lessee"] <> repairMade) "NEEDS COOPERATION" False
    row "a lock that opens only when a deadline passes: needs the lessor" "latelock.l4"
      (["--contract", "lease", "--by", "Lessee"] <> repairMade) "NEEDS COOPERATION" False
    row "a fine for a lock: the lessor is not blamed, and the win rests on the lessee's breach" "t2-shant-fine.l4"
      ["--contract", "deal", "--by", "Lessor"] "UNILATERAL" True
    row "a fine for a lock: the lessee still needs the lessor to leave the door unlocked" "t2-shant-fine.l4"
      (["--contract", "deal", "--by", "Lessee"] <> repairMade) "NEEDS COOPERATION" False
    row "rent paid again and again, for ever: nothing shows that time passes, so it is not settled" "rent.l4"
      ["--contract", "tenancy", "--by", "Tenant"] "unknown" False
    row "a MAY with a deadline and a bare BREACH: the buyer can simply pay" "nameless.l4"
      ["--contract", "deal", "--by", "Buyer"] "UNILATERAL" False
    -- the relay: Pat must hand the job over, which needs Ann's step and then Bob's; the earliest breach decides
    row "relay, after Ann's step on day 2: Bob's breach (day 23) comes before Pat's (day 28), so Pat is not blamed" "relay-seq-breach.l4"
      (["--from-trace", "--events", "1", "--by", "Pat", "--goal", "the job was done"]) "UNILATERAL" True
    row "relay, at the outset: Ann can step on day 21 and Bob then has until day 42, after Pat's day 28" "relay-seq-breach.l4"
      (["--from-trace", "--events", "0", "--by", "Pat", "--goal", "the job was done"]) "NEEDS COOPERATION" False
    row "relay, side by side: Ann's and Bob's breaches (day 21) both come before Pat's" "relay-par-breach.l4"
      (["--from-trace", "--events", "0", "--by", "Pat", "--goal", "the job was done"]) "UNILATERAL" True
    row "relay, after Ann's step on day 7: Bob's breach ties with Pat's on day 28, and a tie is a loss" "relay-seq-day7.l4"
      (["--from-trace", "--events", "1", "--by", "Pat", "--goal", "the job was done"]) "NEEDS COOPERATION" False
    -- a party written in backticks is the party a breach names, however `--by` spells it
    row "a party written in backticks is blamed as itself: the landlord can declare it in default" "backticked-party.l4"
      ["--contract", "lease", "--by", "the tenant"] "NEEDS COOPERATION" False
    row "the same with the backticks in the name given to --by" "backticked-party.l4"
      ["--contract", "lease", "--by", "`the tenant`"] "NEEDS COOPERATION" False
    -- parties built by one constructor are one party to --by Person, and --by 'Person OF Ann' names one of them
    row "Ann and Bob built by one constructor are one party to --by Person, so Bob's choice is the party's" "constructor-parties.l4"
      ["--contract", "deal", "--by", "Person"] "UNILATERAL" False
    row "--by 'Person OF Ann' takes Ann alone: Bob can declare her in default whatever she does" "constructor-parties.l4"
      ["--contract", "deal", "--by", "Person OF Ann"] "NEEDS COOPERATION" False
    -- a party with no act of its own is still a party
    row "a guarantor with no act of its own cannot stop the call, so needs the lender" "guarantor.l4"
      ["--contract", "guarantee", "--by", "Guarantor"] "NEEDS COOPERATION" False
    -- from a position in the history
    row "lease, after the lessor grants access: the lessee can now make the repair alone" "lease.l4"
      (["--from-trace", "--events", "1", "--by", "Lessee"] <> repairMade) "UNILATERAL" False
    row "lease, at day 6 with no access granted: it can no longer happen" "lease.l4"
      (["--from-trace", "--events", "0", "--now", "6", "--by", "Lessee"] <> repairMade) "OUT OF REACH" False
    row "lease with a deposit, after the deposit is paid: the lessor may lock, so still needs the lessor" "lease4.l4"
      (["--from-trace", "--events", "1", "--by", "Lessee"] <> repairMade) "NEEDS COOPERATION" False
    row "a bare BREACH after the deadline: nobody is named, so no answer is given about blame" "nameless.l4"
      ["--from-trace", "--events", "0", "--now", "11", "--by", "Buyer"] "unknown" False
    row "the same, for the goal that nobody is in breach: out of reach" "nameless.l4"
      ["--from-trace", "--events", "0", "--now", "11", "--by", "Buyer", "--goal", "fulfilled"] "OUT OF REACH" False

    it "does not give a verdict the untried part could change, and names what is untried" $ do
      -- the same porch without --chains: the ties through chains of the lessor's acts are not tried
      sout <- answerOf "porch.l4" (["--contract", "lease", "--by", "Lessee"] <> repairMade)
      classOf sout `shouldBe` "unknown"
      sout `shouldSatisfy` ("Not settled: the graph has" `isInfixOf`)
      sout `shouldSatisfy` ("ties through chains of acts" `isInfixOf`)

    it "says a win rests on another's breach only for the plays of the others that end in one" $ do
      -- two independent duties: the buyer is unblamed by paying; if the seller delivers nobody is in breach at all
      sout <- answerOf "independent-duties.l4" ["--contract", "sale", "--by", "Buyer"]
      classOf sout `shouldBe` "UNILATERAL"
      sout `shouldSatisfy` ("The win rests on another's breach in some of the others' plays" `isInfixOf`)

    it "does not guess where the goal cannot be worked out in a state" $ do
      sout <- answerOf "goal-error.l4" ["--contract", "house", "--by", "Tenant", "--goal", "the goal"]
      classOf sout `shouldBe` "unknown"
      sout `shouldSatisfy` ("where the goal could not be worked out" `isInfixOf`)

    it "does not take a graph that was cut short for a typo in the name" $ do
      Output code sout _ <- runL4 bin ["explore", cureDir </> "lease.l4", "--contract", "lease", "--max-depth", "1", "--by", "Lessee", "--goal", "the repair was made"]
      code `shouldNotBe` ExitFailure 1
      classOf sout `shouldBe` "unknown"

    it "prints the answer to stderr with --dot, which has nowhere to carry it" $ do
      Output _ _ serr <- runL4 bin ["explore", cureDir </> "rent.l4", "--contract", "tenancy", "--by", "Tenant", "--dot"]
      serr `shouldSatisfy` ("By Tenant, goal: unblamed" `isInfixOf`)

    -- legalese/l4-ide#1193 meets `--by`: a party that is a rule's input, handed a call. The act
    -- of that party is tried only because the explorer reads the party back from the call, and
    -- `--by Bob` then takes it as Bob's, by the name `candidateParty` spells it with.
    it "takes the act of a party that is a rule's input, handed a call, as that party's" $ do
      sout <- answerOf "handed-call-party.l4" ["--contract", "the deal", "--by", "Bob"]
      classOf sout `shouldBe` "UNILATERAL"
      sout `shouldSatisfy` ("The acts taken as Bob's: PARTY Bob DOES complain" `isInfixOf`)
      sout `shouldNotSatisfy` ("Not settled" `isInfixOf`)
      sout `shouldNotSatisfy` ("Internal error" `isInfixOf`)

    it "says in its first line that unblamed is the default, and how to ask about another goal" $ do
      sout <- answerOf "lease.l4" ["--contract", "lease", "--by", "Lessee"]
      sout `shouldSatisfy` ("By Lessee, goal: unblamed, the default; use --goal to ask about another:" `isInfixOf`)
      sout `shouldNotSatisfy` ("assumed, not ruled" `isInfixOf`)

    it "refuses a party that no act of the graph is spelled like, and says so" $ do
      Output code _ serr <- runL4 bin ["explore", cureDir </> "lease.l4", "--contract", "lease", "--by", "Lessees"]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("--by Lessees: names no party" `isInfixOf`)

    it "says the graph has no act left where nothing can happen any more, and names the breach that names nobody" $ do
      sout <- answerOf "nameless.l4" ["--from-trace", "--events", "0", "--now", "11", "--by", "Buyer"]
      sout `shouldSatisfy` ("The graph has no act left in it, so none of Buyer's is." `isInfixOf`)
      sout `shouldSatisfy` ("a breach that names nobody" `isInfixOf`)

    it "refuses a module that reads the norm log, and says so (review of #893, 2026-12-26)" $ do
      -- a read is answered inside a run, which the explorer's replay does not start: the graph
      -- used to drop the moves whose guards read, with another reason, and look complete
      Output code _ serr <- runL4 bin ["explore", "examples/ok/norm-log/treaty-article-4.l4", "--contract", "the treaty"]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("reads the norm log" `isInfixOf`)
      serr `shouldSatisfy` ("l4 run" `isInfixOf`)
      -- and so does the what-if, which replays the same way
      Output code' _ serr' <- runL4 bin ["lts", "examples/ok/norm-log/treaty-article-4.l4"]
      code' `shouldBe` ExitFailure 1
      serr' `shouldSatisfy` ("l4 lts does not support that yet" `isInfixOf`)

    it "refuses --goal without --by" $ do
      Output code _ serr <- runL4 bin ["explore", cureDir </> "lease.l4", "--contract", "lease", "--goal", "fulfilled"]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("--goal says what --by NAME is after" `isInfixOf`)

    it "says which acts it took as the party's, and what it is not settled on" $ do
      sout <- answerOf "porch.l4" (["--contract", "lease", "--by", "Lessor"] <> repairMade)
      sout `shouldSatisfy` ("The acts taken as Lessor's:" `isInfixOf`)
      sout `shouldSatisfy` ("Not settled:" `isInfixOf`)

    it "puts the answer in the JSON under by, with the acts it took and whether the graph was complete" $ do
      sout <- answerOf "lease.l4" ["--contract", "lease", "--by", "Lessee", "--goal", "the repair was made", "--json"]
      sout `shouldSatisfy` ("\"class\": \"NEEDS COOPERATION\"" `isInfixOf`)
      sout `shouldSatisfy` ("\"graphComplete\": true" `isInfixOf`)

  -- legalese/l4-ide#1193: the party of an act is a call that the rule was handed, and
  -- working it out hits the evaluator's step limit. The act is untried, like any act
  -- whose limit was hit, and the graph is drawn; reading the party back used to end the
  -- exploration with exit 1 and a message about a deadline.
  describe "a party handed a call that hits the step limit" $ do
    it "leaves the act untried and draws the graph, exit 2" $ do
      Output code sout _ <- runL4 bin ["explore", fixtureDir </> "explore-party" </> "limit.l4", "--contract", "expensive", "--max-steps", "100000"]
      code `shouldBe` ExitFailure 2
      sout `shouldSatisfy` ("Coverage:" `isInfixOf`)

  -- smucclaw/l4-ide#1068: clause columns decide which rule a HENCE or LEST
  -- belongs to. A nested rule keeps one written at its own clauses, and ends
  -- at one written at the clauses of the rule it is nested in. Before, the
  -- innermost open rule took it, with exit 0 everywhere, and the residual
  -- `l4 explore` prints was the only place the wrong reading showed; so each
  -- case pins that line whole, and the hanging case pins the verdict too.
  describe "HENCE and LEST belong to the rule whose clauses they line up with" $ do
    let r0Of args = do
          Output code sout _ <- runL4 bin ("explore" : args)
          code `shouldBe` ExitSuccess
          pure [ l | l <- map (dropWhile (== ' ') . filter (/= '\r')) (lines sout), "r0 " `isPrefixOf` l ]

    it "gives the issue's outer LEST to the Seller, and the Buyer's own LEST to the Buyer" $
      r0Of [lestLayoutRepro] >>= (`shouldBe`
        [ "r0  PARTY Seller MUST delivery WITHIN 3 HENCE (PARTY Buyer MUST payment (EXACTLY 100) WITHIN 7 LEST (PARTY Buyer MUST payment (EXACTLY 120) WITHIN 14)) LEST (BREACH BY Seller)" ])

    it "gives the LEST after a rule written on its HENCE's line to the outer rule" $
      r0Of [lestLayoutFixture, "--contract", "sameLine"] >>= (`shouldBe`
        [ "r0  PARTY Seller MUST delivery WITHIN 3 HENCE (PARTY Buyer MUST payment 100 WITHIN 7) LEST (BREACH BY Seller)" ])

    it "chains a HENCE written at the nested rule's own clauses after that rule" $
      r0Of [lestLayoutFixture, "--contract", "henceChain"] >>= (`shouldBe`
        [ "r0  PARTY Seller MUST delivery WITHIN 3 HENCE (PARTY Buyer MUST payment 100 WITHIN 7 HENCE (PARTY Seller MUST delivery WITHIN 9)) LEST (BREACH BY Seller)" ])

    it "keeps a nested rule's LEST at its own clauses when the outer rule's clauses hang right of them" $
      r0Of [lestLayoutHanging, "--contract", "hanging"] >>= (`shouldBe`
        [ "r0  PARTY Seller MUST delivery WITHIN 3 HENCE (PARTY Buyer MUST payment WITHIN 7 LEST (BREACH BY Buyer))" ])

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

    -- smucclaw/l4-ide#1074 (F3, ruled by Meng 2026-11-22: Clause Layout
    -- Rulings F3 A; this test goes with the commit that refuses it): a LEST
    -- at column 1 used to be a bare "unexpected LEST".
    it "refuses a LEST left of its definition, naming the rule above it and where to write it" $ do
      Output code _ serr <- runL4 bin ["check", clauseLayoutOutside]
      code `shouldBe` ExitFailure 1
      filter (/= '\r') serr `shouldSatisfy`
        ("This LEST is at column 1, so it is not part of the rule that starts with PARTY at line 9, column 3: on a later line, a LEST at column 1, where its definition starts (or column 1 inside brackets), or left of both that column and that rule's clauses, ends the rule. To make it that rule's LEST, put what follows its HENCE in brackets, and write the LEST at column 3, in line with that rule's clauses." `isInfixOf`)

    -- smucclaw/l4-ide#1074 (F2): on a rule's first line, a HENCE after its
    -- LEST is that rule's, and the refusal names it; before, it named the
    -- rule outside. Where something outside can still take the HENCE (a
    -- RECORD's continuation), the rule leaves it there, as before.
    it "refuses a HENCE after the LEST on a nested rule's first line, naming that rule" $ do
      Output code _ serr <- runL4 bin ["check", clauseLayoutHeadline]
      code `shouldBe` ExitFailure 1
      filter (/= '\r') serr `shouldSatisfy`
        ("This HENCE is part of the rule that starts with PARTY at line 10, column 9, because it is on that rule's first line. It comes after that rule's LEST. Write HENCE before LEST. If what follows HENCE is a rule, or ends with one, put it in brackets, or that rule can take the LEST." `isInfixOf`)

    it "leaves a HENCE on the first line of a RECORD's rule to the RECORD" $ do
      Output code _ _ <- runL4 bin ["check", clauseLayoutRecord]
      code `shouldBe` ExitSuccess

    -- smucclaw/l4-ide#1074 (F1, ruled by Meng 2026-11-22: Clause Layout
    -- Rulings F1 A; this test goes with the commit that refuses it): a second
    -- LEST on a nested rule's first line is that rule's, where before it went
    -- to the outer rule with exit 0.
    it "refuses a second LEST on a nested rule's first line, naming that rule" $ do
      Output code _ serr <- runL4 bin ["check", clauseLayoutSecondLest]
      code `shouldBe` ExitFailure 1
      filter (/= '\r') serr `shouldSatisfy`
        ("This LEST is part of the rule that starts with PARTY at line 10, column 9, because it is on that rule's first line. That rule already has a LEST, and a rule has one. To give it to the rule that one is nested in, write it on a line of its own at column 3, in line with that rule's clauses." `isInfixOf`)

  -- The setting that chooses the words printed for the modals, once per module
  -- (legalese/l4-ide#1132; doc/reference/syntax/modals.md). Every example is invented.
  describe "@modals chooses the words printed for the modals" $ do
    let render fmt fixture = do
          Output code sout _ <- runL4 bin ["render", "--format", fmt, "--include-imports", fixture]
          code `shouldBe` ExitSuccess
          pure (filter (/= '\r') sout)
        nlg fixture = do
          Output code sout _ <- runL4 bin ["nlg", fixture]
          code `shouldBe` ExitSuccess
          pure (lines (filter (/= '\r') sout))

    it "prints the chosen words in the text of the module's own rule and of an imported one" $ do
      out <- render "text" modalWordsOwnRootFixture
      out `shouldSatisfy` ("The root duty provides that Landlord can enter the flat within 3." `isInfixOf`)
      out `shouldSatisfy`
        ("The library duty provides that Tenant shall pay the rent within 7. Failing that, Tenant is in breach." `isInfixOf`)

    it "does not print the words an imported module chooses, in a module that chooses none" $ do
      out <- render "text" modalWordsPlainRootFixture
      out `shouldSatisfy` ("The root duty provides that Landlord may enter the flat within 3." `isInfixOf`)
      out `shouldSatisfy`
        ("The library duty provides that Tenant must pay the rent within 7. Failing that, Tenant is in breach." `isInfixOf`)
      out `shouldNotSatisfy` ("will" `isInfixOf`)
      out `shouldNotSatisfy` ("is-permitted-to" `isInfixOf`)
      -- and the library on its own does print its own
      lib <- render "text" modalWordsLibFixture
      lib `shouldSatisfy`
        ("The library duty provides that Tenant will pay the rent within 7. Failing that, Tenant is in breach." `isInfixOf`)

    it "keeps the sentence round a chosen word as it was: what follows a permission is still read as one" $ do
      out <- render "text" modalWordsOwnRootFixture
      out `shouldSatisfy` ("If that is done, the library duty." `isInfixOf`)

    it "reads what follows a prohibition from the modal, not from the word chosen for it" $ do
      out <- render "text" modalWordsShantFixture
      out `shouldSatisfy` ("Tenant shall not keep a pet within 30:" `isInfixOf`)
      out `shouldSatisfy` ("(a) If that is not done, Landlord must return the deposit within 7." `isInfixOf`)
      out `shouldSatisfy` ("(b) If that is done, Tenant is in breach." `isInfixOf`)

    it "prints the chosen word in HTML, and in Akoma Ntoso" $ do
      html <- render "html" modalWordsOwnRootFixture
      html `shouldSatisfy` ("<strong>can</strong>" `isInfixOf`)
      html `shouldSatisfy` ("<strong>shall</strong>" `isInfixOf`)
      akn <- render "akn" modalWordsOwnRootFixture
      akn `shouldSatisfy` (" can " `isInfixOf`)

    it "says in JSON what was printed and what chose it, and leaves the modal as it was" $ do
      json <- render "json" modalWordsOwnRootFixture
      json `shouldSatisfy` ("\"modal\":\"may\"" `isInfixOf`)
      json `shouldSatisfy` ("\"modal\":\"must\"" `isInfixOf`)
      json `shouldSatisfy` ("\"modalWord\":\"can\"" `isInfixOf`)
      json `shouldSatisfy` ("\"modalWord\":\"shall\"" `isInfixOf`)
      json `shouldSatisfy` ("\"modalSetting\":\"@modals\"" `isInfixOf`)

    it "says nothing about a word in JSON when the module chose none" $ do
      json <- render "json" modalWordsPlainRootFixture
      json `shouldSatisfy` ("\"modal\":\"may\"" `isInfixOf`)
      json `shouldNotSatisfy` ("modalWord" `isInfixOf`)
      json `shouldNotSatisfy` ("modalSetting" `isInfixOf`)

    it "prints the chosen words in l4 nlg, and the default for a modal it chose none for" $ do
      ls <- nlg modalWordsOwnRootFixture
      ls `shouldSatisfy` ("party `Tenant` shall `pay the rent` has " `elem`)
      ls `shouldSatisfy` ("party `Landlord` can `enter the flat` has " `elem`)
      ls `shouldSatisfy` ("party `Tenant` must not `enter the flat` has " `elem`)
      ls `shouldSatisfy` ("party `Landlord` do `enter the flat` has " `elem`)
      plain <- nlg modalWordsPlainRootFixture
      plain `shouldSatisfy` all (not . ("will" `isInfixOf`))

    it "reads two lines in order, the later one winning a slot both name" $ do
      out <- render "text" modalWordsTwoLinesFixture
      out `shouldSatisfy` ("Tenant shall pay the rent within 7" `isInfixOf`)
      out `shouldSatisfy` ("Landlord can enter the flat within 3" `isInfixOf`)

    it "ignores a line it cannot read, with a warning, and prints every default word" $ do
      out <- render "text" modalWordsMalformedFixture
      out `shouldSatisfy` ("Tenant must pay the rent within 7." `isInfixOf`)
      Output code sout serr <- runL4 bin ["check", modalWordsMalformedFixture]
      code `shouldBe` ExitSuccess
      (sout <> serr) `shouldSatisfy` ("Malformed annotation `@modals`" `isInfixOf`)

    it "prints a chosen word as written in a Hebrew document, and the Hebrew words round it as before" $ do
      out <- render "text" modalWordsHebrewFixture
      out `shouldSatisfy` ("Tenant shall pay the rent" `isInfixOf`)
      -- The fixture chooses "must" for MAY, and "must" is a word the Hebrew
      -- phrasebook translates (to the word for MUST). Printed as written it stays
      -- English; sent through the phrasebook it would turn into Hebrew, and the
      -- Hebrew word for MAY would be gone for the wrong reason.
      out `shouldSatisfy` ("Landlord must enter the flat" `isInfixOf`)
      out `shouldNotSatisfy` ("Landlord \1495\1497\1497\1489 enter the flat" `isInfixOf`)
      -- SHANT is not chosen: the phrasebook still words it
      out `shouldSatisfy` ("Tenant \1488\1505\1493\1512 \1500\1493 enter the flat" `isInfixOf`)
      -- what follows a MUST that fails is still the Hebrew of "if that is not done"
      out `shouldSatisfy` ("\1488\1501 \1500\1488 \1504\1506\1513\1492 \1499\1503" `isInfixOf`)

  -- The verifier footing. Every negative control asserts the finding KIND, not
  -- merely a red exit: a checker that goes red for the wrong reason is a
  -- checker whose green runs mean nothing either.
  describe "l4 verify" $ do
    it "reports no findings on a clean module and exits 0" $ do
      Output code sout serr <- runL4 bin ["verify", verifyCleanFixture]
      code `shouldBe` ExitSuccess
      unless ("0 finding(s)." `isInfixOf` sout) $
        expectationFailure ("expected a zero-finding summary\n" ++ sout ++ serr)

    -- It printed an empty report and exited 0 (from main's #938).
    it "refuses a --decision that names nothing, exit 1" $ do
      Output code _ serr <- runL4 bin ["verify", "--decision", "no such rule", verifyCleanFixture]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("no such rule" `isInfixOf`)

    it "states its propositional bound in the report, not only in the source" $ do
      Output _ sout _ <- runL4 bin ["verify", verifyCleanFixture]
      sout `shouldSatisfy` ("PROPOSITIONAL" `isInfixOf`)
      sout `shouldSatisfy` ("SOUND, not COMPLETE" `isInfixOf`)

    -- Reachability, not prose. Every other subcommand answers
    -- `Invalid option '--help'`, so without the `helper` wired into this one
    -- the footer would exist and be unreadable.
    it "states the same bound in --help, where a caller reads it first" $ do
      Output _ sout _ <- runL4 bin ["verify", "--help"]
      sout `shouldSatisfy` ("PROPOSITIONAL" `isInfixOf`)
      sout `shouldSatisfy` ("--no-coalesce-atoms" `isInfixOf`)

    -- The run receipt sends a reader to `--help` for the FULL statement of the
    -- bound, so `--help` has to render it the way it was written. Plain
    -- `footer` does not: it is `fillSep . words`, which eats every newline and
    -- delivers five separately-quotable paragraphs as one 30-line wall. The
    -- heading is the cheapest discriminator — under reflow it runs straight
    -- into the sentence after it.
    it "renders that bound as paragraphs, not as one reflowed wall" $ do
      Output _ sout _ <- runL4 bin ["verify", "--help"]
      let heading = "WHAT A CLEAN RUN PROVES, AND WHAT IT DOES NOT"
      unless (any ((== heading) . dropWhile (== ' ')) (lines sout)) $
        expectationFailure
          ( "the bound's heading should stand on its own line; optparse's\n\
            \`footer` reflows it into the following sentence. Got:\n"
              ++ sout
          )

    it "emits a well-shaped JSON envelope with ok=true on a clean module" $ do
      env <- jsonEnvelope bin ["verify", verifyCleanFixture, "--format", "json"]
      objField env "ok" `shouldBe` Just (Bool True)
      objField env "decisions" `shouldSatisfy` (/= Nothing)
      objField env "bound" `shouldSatisfy` (/= Nothing)
      case objField env "summary" >>= (`objField` "findings") of
        Just (Number n) -> n `shouldBe` 0
        other -> expectationFailure ("expected summary.findings, got " ++ show other)

    it "goes RED on a decision no assignment can satisfy" $
      expectVerifyFinding bin verifyUnsatFixture "unsat"

    it "goes RED on an OR limb that cannot hold where it sits" $ do
      expectVerifyFinding bin verifyDeadBranchFixture "dead-branch"
      -- Exactly one finding, at its place in the normal form. The rule as
      -- written is walked too, for a redundant condition, and a dead branch is
      -- not looked for there; reported from both walks, it would be here twice.
      env <- jsonEnvelope bin ["verify", verifyDeadBranchFixture, "--format", "json"]
      lookup "`one limb is inoperative`" (findingSitesByDecision env)
        `shouldBe` Just [("dead-branch", "body.and[1].or[0]")]

    it "goes RED on a conjunct its own siblings already entail" $
      expectVerifyFinding bin verifyVacuousGuardFixture "vacuous-guard"

    it "goes RED on an unsatisfiable rule scope" $ do
      Output code sout _ <-
        runL4 bin ["verify", verifySeamFixture, "--format", "json"
                  , "--decision", "`a rule that reaches nobody`"]
      code `shouldBe` ExitFailure 1
      sout `shouldSatisfy` ("\"vacuous-guard\"" `isInfixOf`)

    it "goes RED when a rule's Complies verdict is unreachable" $ do
      Output code sout _ <-
        runL4 bin ["verify", verifySeamFixture, "--format", "json"
                  , "--decision", "`everyone in scope is in breach`"]
      code `shouldBe` ExitFailure 1
      sout `shouldSatisfy` ("\"unreachable-outcome\"" `isInfixOf`)

    it "goes RED when a rule's InBreach verdict is unreachable" $ do
      Output code sout _ <-
        runL4 bin ["verify", verifySeamFixture, "--format", "json"
                  , "--decision", "`a requirement that adds nothing`"]
      code `shouldBe` ExitFailure 1
      sout `shouldSatisfy` ("\"unreachable-outcome\"" `isInfixOf`)

    -- The seam's findings are the normal form's, and each is reported once:
    -- the walk over the rule as written looks only for a redundant condition,
    -- so a finding that walk repeated would show here as a second copy.
    it "reports each finding at a rule's seam once, at its place in the normal form" $ do
      env <- jsonEnvelope bin ["verify", verifySeamFixture, "--format", "json"]
      let found = findingSitesByDecision env
      lookup "`a rule that reaches nobody`" found `shouldBe` Just [("vacuous-guard", "body.scope")]
      lookup "`everyone in scope is in breach`" found `shouldBe` Just [("unreachable-outcome", "body")]
      lookup "`a requirement that adds nothing`" found `shouldBe` Just [("unreachable-outcome", "body")]
      -- None of them is placed in the source: the normal form is not in it.
      [ nm | (nm, f) <- findingObjectsByDecision env, isJust (objField f "writtenAt") ] `shouldBe` []
      -- An unsatisfiable requirement, in a fixture of its own: the walk over
      -- the rule as written reaches it too, and would say `unsat` a second
      -- time if it reported one.
      nested <- jsonEnvelope bin ["verify", verifyUnsatRequirementFixture, "--format", "json"]
      lookup "`a requirement nobody can meet`" (findingSitesByDecision nested)
        `shouldBe` Just [("unreachable-outcome", "body"), ("unsat", "body.requirement")]
      [ nm | (nm, f) <- findingObjectsByDecision nested, isJust (objField f "writtenAt") ] `shouldBe` []

    -- `x XOR y` normalises into a CNF containing `x OR NOT x`; reporting that
    -- clause as a vacuous guard would fire on ordinary drafting and teach the
    -- reader to ignore the tool. verify-clean.l4's first decision IS an xor, so
    -- this is measured, not asserted. What keeps the clause out now is that
    -- redundancy is looked for in the rule as written, where the clause does
    -- not exist (smucclaw/l4-ide#1093). The gate that used to keep it out, that
    -- a condition true on its own is not reported, is not reached by this
    -- file; `a condition true on its own` in verify-covered-alternatives.l4
    -- is what pins it.
    it "does not report the tautological clauses CNF distribution manufactures" $ do
      Output code sout _ <- runL4 bin ["verify", verifyCleanFixture, "--format", "json"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` (not . ("vacuous-guard" `isInfixOf`))

    -- smucclaw/l4-ide#1093. The normal form also manufactures clauses that are
    -- CONTINGENTLY entailed by their siblings: `(a AND b) OR ((NOT a) AND e)`
    -- distributes into four clauses, and the last, `b OR e`, follows from the
    -- two before it. Nothing the drafter wrote is redundant in any rule of this
    -- file, so nothing may be reported and the run exits 0. Before the fix,
    -- `eligible` had one finding, `three ways in` nine, and `exclusive rows`
    -- one, on the negation of the first row that the second row carries;
    -- `eligible, as a choice` was already clean (an IF is expanded after the
    -- normal form, so nothing is distributed) and is the control.
    it "does not report a clause the normal form manufactured, however it is entailed" $ do
      Output code sout serr <- runL4 bin ["verify", verifyManufacturedClausesFixture, "--format", "json"]
      unless (code == ExitSuccess) $
        expectationFailure ("expected exit 0, got " ++ show code ++ "\n" ++ sout ++ serr)
      env <- jsonEnvelope bin ["verify", verifyManufacturedClausesFixture, "--format", "json"]
      let found = findingSitesByDecision env
      lookup "eligible" found `shouldBe` Just []
      lookup "`eligible, as a choice`" found `shouldBe` Just []
      lookup "`three ways in`" found `shouldBe` Just []
      lookup "`exclusive rows`" found `shouldBe` Just []
      -- Clean because all four were analysed, not because some were skipped.
      case objField env "summary" of
        Just summ -> do
          objField summ "analysed" `shouldBe` Just (Number 4)
          objField summ "skipped" `shouldBe` Just (Number 0)
        Nothing -> expectationFailure "expected a summary"

    -- The other half of #1093: a condition the drafter DID write that excludes
    -- nothing is still reported, once, at the place it sits in the rule as
    -- written, and the report says where that is in the source. Before the
    -- fix, `a hurdle in two parts` had two findings, one per clause of the
    -- condition's normal form, and `a hurdle inside a limb` was reported at
    -- `body.and[1]`, a conjunction the rule as written does not have. The
    -- requirement case, the row of a BRANCH and verify-vacuous-guard.l4 read
    -- the same either way, and are the controls. So are what an ELSE and an
    -- OTHERWISE say, a call that reads through to a condition already asked
    -- for, and a redundant condition in a test, which is not checked.
    it "reports a redundant condition the drafter wrote, once, where it is written" $ do
      env <- jsonEnvelope bin ["verify", verifyWrittenGuardsFixture, "--format", "json"]
      let found = findingSitesByDecision env
      lookup "`a hurdle in two parts`" found `shouldBe` Just [("vacuous-guard", "body.and[1]")]
      lookup "`a hurdle inside a limb`" found `shouldBe` Just [("vacuous-guard", "body.or[0].and[1]")]
      lookup "`a hurdle in the requirement`" found `shouldBe` Just [("vacuous-guard", "body.requirement.and[1]")]
      lookup "`a hurdle in a row`" found `shouldBe` Just [("vacuous-guard", "body.and[1].and[1]")]
      plain <- jsonEnvelope bin ["verify", verifyVacuousGuardFixture, "--format", "json"]
      lookup "`the second hurdle is not one`" (findingSitesByDecision plain)
        `shouldBe` Just [("vacuous-guard", "body.and[1]")]
      -- Where each is written: the condition's first word, not a bracket
      -- before it. The type checker hands an operator's brackets to its first
      -- operand, so before this was fixed the `a` that opens `(a AND b)` was
      -- placed at the bracket that opens the group around it.
      lookup "`a hurdle in two brackets`" found `shouldBe` Just [("vacuous-guard", "body.and[1].or[0].and[0]")]
      lookup "`a hurdle in an ELSE`" found `shouldBe` Just [("vacuous-guard", "body.and[1].and[1]")]
      lookup "`a hurdle in an OTHERWISE`" found `shouldBe` Just [("vacuous-guard", "body.or[1].and[1].and[1]")]
      lookup "`a hurdle through a call`" found `shouldBe` Just [("vacuous-guard", "body.and[1]")]
      lookup "either" found `shouldBe` Just []
      lookup "`a hurdle in a test`" found `shouldBe` Just []
      -- Under a NOT, a conjunct the context entails is the normal form's dead
      -- branch, and is reported as that alone. Before this was fixed each was
      -- reported twice, also as a redundant condition under the NOT.
      lookup "`a hurdle under a NOT`" found `shouldBe` Just [("dead-branch", "body.and[1].or[0]")]
      lookup "`a hurdle in an alternative under a NOT`" found `shouldBe` Just [("dead-branch", "body.and[2].or[0]")]
      -- A conjunct under a NOT that the normal form reports no dead branch for
      -- is reported as a redundant condition: one only its sibling entails,
      -- and one whose NOT sits in an alternative, which the normal form
      -- distributes away. Skipping every entailed conjunct under a NOT lost
      -- both, and skipping those the outer context entails lost the second.
      lookup "`a hurdle inside a NOT`" found `shouldBe` Just [("vacuous-guard", "body.and[1].not.and[1]")]
      lookup "`a hurdle under a NOT in an alternative`" found `shouldBe` Just [("vacuous-guard", "body.or[0].and[1].not.and[0]")]
      source <- lines <$> readFile verifyWrittenGuardsFixture
      let startsWith nm want =
            case [ (line, col)
                 | (nm', f) <- findingObjectsByDecision env, nm' == nm
                 , Just w <- [objField f "writtenAt"]
                 , Just (Number line) <- [objField w "line"]
                 , Just (Number col) <- [objField w "column"]
                 ] of
              [(line, col)] ->
                take (length want) (drop (round col - 1) (headOr "" (drop (round line - 1) source)))
                  `shouldBe` want
              other -> expectationFailure ("expected one writtenAt for " ++ nm ++ ", got " ++ show other)
      startsWith "`a hurdle in two parts`" "x OR (q AND r))"
      startsWith "`a hurdle inside a limb`" "p OR q))"
      startsWith "`a hurdle in the requirement`" "x OR y))"
      startsWith "`a hurdle in a row`" "x OR y)"
      startsWith "`a hurdle in two brackets`" "a AND b) OR c)"
      startsWith "`a hurdle in an ELSE`" "x OR y)"
      startsWith "`a hurdle in an OTHERWISE`" "x OR y)"
      startsWith "`a hurdle through a call`" "`either` a b"
      -- Before this was fixed, the call was placed at the bracket that opens
      -- its first argument.
      lookup "`a hurdle through an infix call`" found `shouldBe` Just [("vacuous-guard", "body.and[2]")]
      startsWith "`a hurdle through an infix call`" "a AND b) `or else` c)"
      startsWith "`a hurdle inside a NOT`" "a OR b))"
      -- A condition whose first word is a parameter is placed in the local
      -- definition, where it is written, not at the argument of the call.
      [ round line :: Int
        | (nm, f) <- findingObjectsByDecision env, nm == "`a hurdle in a definition`"
        , Just w <- [objField f "writtenAt"], Just (Number line) <- [objField w "line"] ]
        `shouldBe` [60, 60]
      Output _ text _ <- runL4 bin ["verify", verifyWrittenGuardsFixture]
      text `shouldSatisfy` ("[vacuous-guard] at body.or[0].and[1], written at 23:16" `isInfixOf`)
      -- With --no-coalesce-atoms nothing is read through, so each call is an
      -- atom of its own and adds a condition; the rest read the same.
      separate <- jsonEnvelope bin ["verify", verifyWrittenGuardsFixture, "--format", "json", "--no-coalesce-atoms"]
      let found' = findingSitesByDecision separate
          throughCalls = ["`a hurdle through a call`", "`a hurdle through an infix call`"]
      lookup "`a hurdle through a call`" found' `shouldBe` Just []
      lookup "`a hurdle through an infix call`" found' `shouldBe` Just []
      filter ((`notElem` throughCalls) . fst) found'
        `shouldBe` filter ((`notElem` throughCalls) . fst) found

    -- Under a NOT, a conjunct the context entails is left out where the
    -- normal form reports its negation as a dead branch. That dead branch has
    -- to be in the same part of the rule, the scope or the requirement, and
    -- have no atom the NOT does not have. Matched by meaning anywhere in the
    -- rule, as for a while during the fix of smucclaw/l4-ide#1093, the first,
    -- third and fourth decisions lost their redundant condition; this test
    -- failed on that build. unstable reports the first and the third, at the
    -- normal form's clauses, and not the fourth. The first needs either
    -- bound, the third the bound on atoms and the fourth the bound on the
    -- part. The second and the fifth are the controls: the dead branch is the
    -- condition's own, and is reported alone. The sixth needs the NOTs
    -- counted: under two, a condition is not read the other way round, and
    -- leaving it out under any number of NOTs lost its `a`
    -- (`body.and[2].not.not.and[0]`); this test failed on that build.
    it "reports a condition under a NOT that a dead branch elsewhere in the rule means" $ do
      env <- jsonEnvelope bin ["verify", verifyDeadBranchElsewhereFixture, "--format", "json"]
      let found = findingSitesByDecision env
          dead site = ("dead-branch", site)
          guard site = ("vacuous-guard", site)
      lookup "`the dead branch is in the scope`" found
        `shouldBe` Just [dead "body.scope.and[1].or[1]", dead "body.requirement.and[1].or[1]", guard "body.requirement.and[1].not.and[1]"]
      lookup "`no dead branch in the scope`" found
        `shouldBe` Just [dead "body.requirement.and[1].or[1]", guard "body.requirement.and[1].not.and[1]"]
      lookup "`the dead branch is a call`" found
        `shouldBe` Just [dead "body.and[1].or[1]", dead "body.and[4].or[2]", guard "body.and[1].not.and[1]"]
      lookup "`the dead branch is in the requirement`" found
        `shouldBe` Just [dead "body.requirement.and[1].or[0]", guard "body.scope.or[0].and[1].not.and[0]"]
      lookup "`the dead branch is the call under the NOT`" found
        `shouldBe` Just [dead "body.and[1].or[0]"]
      lookup "`a condition under two NOTs`" found
        `shouldBe` Just [dead "body.and[1].or[0]", guard "body.and[0]", guard "body.and[2].not.not.and[0]"]
      lookup "either" found `shouldBe` Just []
      [ (round line, round col) :: (Int, Int)
        | (_, f) <- findingObjectsByDecision env
        , Just w <- [objField f "writtenAt"]
        , Just (Number line) <- [objField w "line"]
        , Just (Number col) <- [objField w "column"] ]
        `shouldBe` [(20, 66), (26, 42), (33, 24), (43, 18), (60, 5), (60, 42)]

    -- A local definition used more than once. `both qualify` and `either
    -- qualifies` get a finding nothing in them deserves, at the `c` each use
    -- repeats: the limit the help and the doc page state, pinned so that its
    -- fix shows here. The rest are true findings, each placed where the
    -- definition writes it, or, for a bare parameter (`a parameter twice`),
    -- at the argument the use passes in. Judging a definition's copies as
    -- one, tried while smucclaw/l4-ide#1093 was fixed, removed the first two
    -- and hid every other; this test failed on that build, with no finding on
    -- any of the seven. The last decision, added since, has both: its
    -- `p OR c` is redundant and is reported where it is written, at line 87,
    -- while the definition's `a` and `b`, at line 89, are reported only
    -- because the other use repeats them, which is the same limit.
    it "reports a condition in a local definition used twice, once for each use" $ do
      env <- jsonEnvelope bin ["verify", verifyDefinitionUsedTwiceFixture, "--format", "json"]
      let found = findingSitesByDecision env
          guards sites = Just [("vacuous-guard", site) | site <- sites]
          at i = "body.and[" ++ show (i :: Int) ++ "]"
          linesOf nm =
            [ round line :: Int
            | (nm', f) <- findingObjectsByDecision env, nm' == nm
            , Just w <- [objField f "writtenAt"], Just (Number line) <- [objField w "line"] ]
          alt i = "body.and[1].or[" ++ show (i :: Int) ++ "]"
      lookup "`both qualify`" found `shouldBe` guards (map at [1, 3])
      lookup "`either qualifies`" found `shouldBe` guards ["body.or[1]", "body.or[3]"]
      lookup "`a parameter twice`" found `shouldBe` guards (map at [0, 1])
      lookup "`the same call twice`" found `shouldBe` guards (map at [0 .. 3])
      lookup "`a name twice`" found `shouldBe` guards (map at [1 .. 4])
      lookup "`a LET name twice`" found `shouldBe` guards (map at [1 .. 4])
      lookup "`a name twice in an OR`" found `shouldBe` guards (map alt [0 .. 3])
      lookup "`a definition with no parameters twice`" found
        `shouldBe` guards ["body.and[2]", "body.and[2].or[0].and[0]", "body.and[2].or[0].and[1]"]
      map linesOf
          [ "`both qualify`", "`either qualifies`", "`a parameter twice`", "`the same call twice`"
          , "`a name twice`", "`a LET name twice`", "`a name twice in an OR`"
          , "`a definition with no parameters twice`" ]
        `shouldBe` [[18, 18], [30, 30], [38, 38], [52, 52, 52, 52], [60, 60, 60, 60], [65, 65, 65, 65], [76, 76, 76, 76], [87, 89, 89]]

    -- An alternative the others already cover adds nothing, and is reported
    -- where it is written, under a NOT too. Looking in the normal form, as
    -- l4 verify did before smucclaw/l4-ide#1093 was fixed, finds all three, at
    -- clauses with no place in the source. Once the normal form was no longer
    -- looked in for redundancy, none of the three was reported, because the
    -- rule as written was checked for a redundant condition of a conjunction
    -- only; this test failed on that build.
    -- Decisions 4 to 6 are the controls: alternatives that each let a case
    -- through, one covered only because the condition it sits in is itself
    -- redundant (reported once, at that condition), and a condition true on
    -- its own. The seventh, two alternatives that cover each other, is
    -- reported at both, as the help says.
    it "reports an alternative the others already cover, once, where it is written" $ do
      env <- jsonEnvelope bin ["verify", verifyCoveredAlternativesFixture, "--format", "json"]
      let found = findingSitesByDecision env
      lookup "absorbed" found `shouldBe` Just [("vacuous-guard", "body.or[0]")]
      lookup "`absorbed under a NOT`" found `shouldBe` Just [("vacuous-guard", "body.not.or[0]")]
      lookup "`absorbed inside a condition`" found `shouldBe` Just [("vacuous-guard", "body.and[1].or[2]")]
      lookup "`two ways in`" found `shouldBe` Just []
      lookup "`covered by the context`" found `shouldBe` Just [("vacuous-guard", "body.and[1]")]
      lookup "`a condition true on its own`" found `shouldBe` Just []
      lookup "`covering each other`" found `shouldBe` Just [("vacuous-guard", "body.or[0]"), ("vacuous-guard", "body.or[1]")]
      let placed =
            [ (nm, line, msg)
            | (nm, f) <- findingObjectsByDecision env
            , Just w <- [objField f "writtenAt"]
            , Just (Number line) <- [objField w "line"]
            , Just (String msg) <- [objField f "message"]
            ]
          lineOf nm = [round line :: Int | (nm', line, _) <- placed, nm' == nm]
      lineOf "absorbed" `shouldBe` [15]
      lineOf "`absorbed under a NOT`" `shouldBe` [22]
      lineOf "`absorbed inside a condition`" `shouldBe` [28]
      [msg | (nm, _, msg) <- placed, nm == "absorbed"]
        `shouldSatisfy` all ("this alternative is already covered by the ones it is joined with" `T.isPrefixOf`)

    -- The weaker mode is documented as weaker; pin that it is not SILENTLY
    -- weaker. `x` here is a nullary reference to a GIVEN binder, so the two
    -- occurrences share a unique with or without coalescing and the finding
    -- survives. What --no-coalesce-atoms drops is compound leaves, which this
    -- fixture deliberately does not have.
    it "still finds a binder-level contradiction with --no-coalesce-atoms" $ do
      Output code _ _ <- runL4 bin ["verify", verifyUnsatFixture, "--no-coalesce-atoms"]
      code `shouldBe` ExitFailure 1

    -- smucclaw/l4-ide#1095. A decision whose body IS the literal FALSE is a
    -- constant the drafter chose ("the text says no", a provision switched
    -- off), not "a requirement nobody can meet"; one whose body is the literal
    -- TRUE already got no finding. Both spellings, `DECIDE ... IF` and
    -- `... MEANS`, are listed as constants, counted in the summary, and the
    -- run exits 0. Before the fix the two FALSE ones were each reported
    -- `unsat` and the run exited 1.
    it "lists a decision whose body is the literal FALSE or TRUE as a constant, not a finding" $ do
      Output code text serr <- runL4 bin ["verify", verifyConstantsFixture]
      unless (code == ExitSuccess) $
        expectationFailure ("expected exit 0, got " ++ show code ++ "\n" ++ text ++ serr)
      text `shouldSatisfy` ("`the schedule applies`  (0 atoms, 1 ladder nodes) — a constant: its body is the literal FALSE, so there is nothing to check" `isInfixOf`)
      text `shouldSatisfy` ("`the rule is in force`  (0 atoms, 1 ladder nodes) — a constant: its body is the literal TRUE, so there is nothing to check" `isInfixOf`)
      text `shouldSatisfy` ("3 of the analysed decision(s) are constants" `isInfixOf`)
      env <- jsonEnvelope bin ["verify", verifyConstantsFixture, "--format", "json"]
      [ (nm, c)
        | Just (Array ds) <- [objField env "decisions"]
        , d <- toList ds
        , Just (String nm) <- [objField d "name"]
        , Just (String c) <- [objField d "constant"]
        ]
        `shouldBe` [ ("`the schedule applies`", "FALSE")
                   , ("`the waiver was signed`", "FALSE")
                   , ("`the rule is in force`", "TRUE") ]
      case objField env "summary" of
        Just summ -> do
          objField summ "constants" `shouldBe` Just (Number 3)
          objField summ "analysed" `shouldBe` Just (Number 3)
          objField summ "skipped" `shouldBe` Just (Number 0)
          objField summ "findings" `shouldBe` Just (Number 0)
        Nothing -> expectationFailure "expected a summary"

    -- The controls for #1095: only a body that IS the literal is a constant.
    -- A contradiction written out is still `unsat`, and a rule that reads
    -- through a constant keeps the finding the constant gives it. Those four
    -- findings read the same before the fix and after it; the constant FALSE
    -- the file also holds was reported `unsat` before.
    it "keeps the findings of a rule that reads through a constant, or contradicts itself" $ do
      env <- jsonEnvelope bin ["verify", verifyConstantsReadThroughFixture, "--format", "json"]
      let found = findingsByDecision env
      lookup "`false either way`" found `shouldBe` Just ["unsat"]
      lookup "`nobody can satisfy this`" found `shouldBe` Just ["unsat"]
      lookup "`needs the waiver`" found `shouldBe` Just ["unsat"]
      lookup "`x cannot matter`" found `shouldBe` Just ["unreachable-outcome"]
      lookup "`the waiver was signed`" found `shouldBe` Just []
      lookup "`the rule is in force`" found `shouldBe` Just []
      -- Only a constant carries the key: a decision that reads through one is
      -- not one.
      [ nm
        | Just (Array ds) <- [objField env "decisions"]
        , d <- toList ds
        , Just (String nm) <- [objField d "name"]
        , isJust (objField d "constant")
        ]
        `shouldBe` ["`the waiver was signed`", "`the rule is in force`"]

    -- #1095's third ask: a finding on a rule that reads through a constant names
    -- the constant, because the cause is usually intended, and "x cannot
    -- matter" alone does not say why. A finding that reads through no constant
    -- says nothing of the kind, and one is named only where it can be why.
    it "names the constant a finding reads through" $ do
      env <- jsonEnvelope bin ["verify", verifyConstantsReadThroughFixture, "--format", "json"]
      let messages nm =
            [ T.unpack m
            | (nm', f) <- findingObjectsByDecision env, nm' == nm
            , Just (String m) <- [objField f "message"]
            ]
          names nm want = case messages nm of
            [m] | want `isInfixOf` m -> pure ()
            other -> expectationFailure ("expected one finding on " ++ nm ++ " saying " ++ show want ++ ", got " ++ show other)
          namesNone nm = case messages nm of
            [m] | not ("constant" `isInfixOf` m) -> pure ()
            other -> expectationFailure ("expected one finding on " ++ nm ++ " naming no constant, got " ++ show other)
      names "`needs the waiver`" "It reads through VerifyConstantsReadThroughFixture.`the waiver was signed`, which is the constant FALSE."
      names "`x cannot matter`" "It reads through VerifyConstantsReadThroughFixture.`the rule is in force`, which is the constant TRUE."
      namesNone "`nobody can satisfy this`"
      namesNone "`false either way`"
      -- A rule whose meaning is FALSE only once read through is not called a
      -- constant: the listing does not list it as one.
      names "`needs the recorded waiver`" "It reads through VerifyConstantsReadThroughFixture.`the waiver, as recorded`, whose meaning is FALSE."
      -- Only a constant of the finding's sign is named: the FALSE one for a
      -- rule TRUE for no input, the TRUE one for a rule TRUE for every input.
      -- Before this was fixed, both were named on each.
      names "`needs the waiver while in force`" "the constant FALSE."
      messages "`needs the waiver while in force`" `shouldSatisfy` all (not . ("TRUE." `isSuffixOf`))
      [ m | (nm, f) <- findingObjectsByDecision env, nm == "`x cannot matter, whatever the waiver`"
          , objField f "kind" == Just (String "unreachable-outcome"), Just (String m) <- [objField f "message"] ]
        `shouldSatisfy` \ms -> length ms == 1 && all (\m -> "the constant TRUE." `T.isSuffixOf` m && not ("FALSE." `T.isInfixOf` m)) ms
      -- Under a NOT a constant stands for the other literal. The constant TRUE
      -- under a NOT can make a rule TRUE for no input, so it is named there;
      -- inside a condition reported as entailed, which it cannot make hold,
      -- it is not. Before this was fixed, the sign ignored the NOT: the first
      -- named nothing and the second named the constant.
      names "`needs the rule not in force`" "It reads through VerifyConstantsReadThroughFixture.`the rule is in force`, which is the constant TRUE."
      let messagesAt nm site =
            [ T.unpack m
            | (nm', f) <- findingObjectsByDecision env, nm' == nm
            , objField f "site" == Just (String site)
            , Just (String m) <- [objField f "message"]
            ]
      messagesAt "`a NOT over the constant TRUE`" "body.and[1]"
        `shouldSatisfy` \ms -> length ms == 1 && not (any ("reads through" `isInfixOf`) ms)
      messagesAt "`a NOT over the constant TRUE`" "body.and[1].or[1]"
        `shouldSatisfy` \ms -> length ms == 1 && all ("which is the constant TRUE." `isSuffixOf`) ms
      -- So does a constant in the scope of an IMPLIES, for a finding that the
      -- scope entails the requirement. Before this was fixed, that finding
      -- read the scope and the requirement as if both had to hold: the first
      -- named the constant TRUE, which the scope entails the requirement
      -- without, and the second named nothing.
      messagesAt "`in force, and x, means x`" "body"
        `shouldSatisfy` \ms -> length ms == 1 && not (any ("reads through" `isInfixOf`) ms)
      messagesAt "`signed, or x, means x`" "body"
        `shouldSatisfy` \ms -> length ms == 1 && all ("`the waiver was signed`, which is the constant FALSE." `isSuffixOf`) ms

    -- A rule written as DECIDE clauses is analysed as the CONSIDER it stands for.
    -- Before, it was skipped as not boolean; then its generated nesting made
    -- the analysis report a dead limb that is only the clause that returns
    -- FALSE, which the hand-written CONSIDER next to it does not.
    it "analyses a clause group, and finds in it what it finds in the CONSIDER written by hand" $ do
      Output code sout _ <- runL4 bin ["verify", verifyClauseGroupFixture, "--format", "json"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("\"analysed\":2" `isInfixOf`)
      sout `shouldSatisfy` ("\"skipped\":0" `isInfixOf`)
      sout `shouldSatisfy` ("\"findings\":0" `isInfixOf`)

    -- The two forms are one rule, so `l4 verify` counts them alike: the same
    -- leaves, the same questions among them (one atomId each), the same ladder,
    -- and a call in a clause is read through as it is in the CONSIDER.
    it "counts a clause group's atoms, and reads its calls, as it does the CONSIDER written by hand" $ do
      for_ [ (verifyClauseGroupFixture, "covered", "`covered by hand`", 0)
           , (verifyClauseGroupCallFixture, "paid", "`paid by hand`", 1)
           , (verifyClauseTableFixture, "`colour rule`", "`colour rule by hand`", 0)
           , (verifyClauseTableFixture, "`either rule`", "`either rule by hand`", 0) ] \ (fixture, clauses, hand, calls) -> do
        env <- jsonEnvelope bin ["verify", fixture, "--format", "json"]
        let stats nm =
              [ (k, v)
              | Just (Array ds) <- [objField env "decisions"]
              , d <- toList ds
              , objField d "name" == Just (String nm)
              , k <- ["analysed", "atoms", "atomClasses", "ladderNodes", "callsReadThrough", "callsLeftOpaque", "findings"]
              , Just v <- [objField d k]
              ]
        length (stats clauses) `shouldBe` 7
        lookup "analysed" (stats clauses) `shouldBe` Just (Bool True)
        lookup "callsReadThrough" (stats clauses) `shouldBe` Just (Number calls)
        stats clauses `shouldBe` stats hand

    -- Reading a table's clauses as their CONSIDER comes before putting any other
    -- binding in. In the other order the clauses' shared fall-through was walked
    -- once for every branch that reached it: this 25-row table of two enums did
    -- not finish in 4 GiB (killed after 27 s on 9d7f5829e), and its CONSIDER takes
    -- a moment. The bound is generous; the failure it guards against is not slow
    -- but unbounded.
    it "analyses a 25-row table of two enums in moments, as the CONSIDER written by hand" $ do
      mOut <- runL4Within 60 bin ["verify", verifyClauseTableLargeFixture, "--format", "json"]
      case mOut of
        Nothing -> expectationFailure "l4 verify did not finish a 25-row clause table within 60 s"
        Just (Output code sout _) -> do
          code `shouldBe` ExitSuccess
          case eitherDecode (BSL8.fromStrict (TE.encodeUtf8 (T.pack sout))) of
            Left err -> expectationFailure ("JSON parse failed: " ++ err)
            Right env -> do
              let stats nm =
                    [ (k, v)
                    | Just (Array ds) <- [objField env "decisions"]
                    , d <- toList ds
                    , objField d "name" == Just (String nm)
                    , k <- ["analysed", "atoms", "atomClasses", "ladderNodes", "findings"]
                    , Just v <- [objField d k]
                    ]
              lookup "analysed" (stats "`table rule`") `shouldBe` Just (Bool True)
              stats "`table rule`" `shouldBe` stats "`table rule by hand`"

    -- A rule over --max-nodes is told so before its ladder is drawn. The ladder
    -- is the rule's normal form, which has 2^22 clauses here: drawn first, it
    -- gave no answer in a minute (#1412). The limit is generous; the failure it
    -- guards against is not slow but unbounded.
    it "skips an OR of 22 two-condition ANDs at once, with its reason, without drawing its normal form" $ do
      mOut <- runL4Within 20 bin ["verify", verifyWideAlternativesFixture, "--format", "json"]
      case mOut of
        Nothing -> expectationFailure "l4 verify did not finish an OR of 22 two-condition ANDs within 20 s"
        Just (Output code sout _) -> do
          code `shouldBe` ExitSuccess
          case eitherDecode (BSL8.fromStrict (TE.encodeUtf8 (T.pack sout))) of
            Left err -> expectationFailure ("JSON parse failed: " ++ err)
            Right env -> do
              let decisions =
                    [ d
                    | Just (Array ds) <- [objField env "decisions"]
                    , d <- toList ds
                    ]
              map (`objField` "name") decisions `shouldBe` [Just (String "`any of the exemptions`")]
              map (`objField` "analysed") decisions `shouldBe` [Just (Bool False)]
              [ T.takeWhile (/= ';') why | d <- decisions, Just (String why) <- [objField d "reason"] ]
                `shouldBe` ["ladder exceeds --max-nodes=4096"]
              case objField env "summary" of
                Just summ -> do
                  objField summ "analysed" `shouldBe` Just (Number 0)
                  objField summ "skipped" `shouldBe` Just (Number 1)
                Nothing -> expectationFailure "expected a summary"

    -- A bound below 1 would refuse every rule by its size before any other
    -- reason could be told, so it is refused, as the editor's request refuses it.
    it "refuses --max-nodes 0" $ do
      Output code _ serr <- runL4 bin ["verify", verifyWideAlternativesFixture, "--max-nodes", "0"]
      code `shouldNotBe` ExitSuccess
      serr `shouldSatisfy` isInfixOf "expected a whole number above 0"

    -- A rule that CALLS a rule written as clauses too long to read through. The
    -- callee is refused on its own line; the call is left as a box with the
    -- reason, as any other call whose meaning cannot be drawn. It used to be
    -- unfolded raw and its clauses' LETs drawn as one leaf: here a meaningless
    -- "read through", and with long clause bodies no answer at all (killed at
    -- 100 s and 2.7 GB in review).
    it "leaves a call to clauses too long to read through as a box, and says why" $ withSystemTempDirectory "l4-cli-test-too-long-callee" \dir -> do
      let file = dir </> "too-long-callee.l4"
      writeFile file tooLongCalleeSource
      mOut <- runL4Within 60 bin ["verify", file, "--format", "json"]
      case mOut of
        Nothing -> expectationFailure "l4 verify did not finish within 60 s on a caller of clauses too long to read through"
        Just (Output _ sout _) -> case eitherDecode (BSL8.fromStrict (TE.encodeUtf8 (T.pack sout))) of
          Left err -> expectationFailure ("JSON parse failed: " ++ err)
          Right env -> do
            let decisionNamed nm =
                  [ d
                  | Just (Array ds) <- [objField env "decisions"]
                  , d <- toList ds
                  , objField d "name" == Just (String nm)
                  ]
            map (`objField` "analysed") (decisionNamed "bigrule") `shouldBe` [Just (Bool False)]
            case decisionNamed "caller" of
              [d] -> case objField d "callsLeftOpaque" of
                Just (Array opaque) ->
                  [why | String why <- toList opaque] `shouldSatisfy` any ("too long to draw" `T.isInfixOf`)
                other -> expectationFailure ("expected callsLeftOpaque on caller, got " ++ show other)
              other -> expectationFailure ("expected one decision named caller, got " ++ show other)

    -- A clause group whose ladder is one box (a column matches JUST x, a list
    -- and the like, which the ladder does not break down) is not reported as
    -- clean: there was nothing to check.
    it "says it did not analyse a clause group the ladder could not break down" $ do
      env <- jsonEnvelope bin ["verify", verifyClauseGroupMaybeFixture, "--format", "json"]
      let reasons =
            [ (nm, analysed, reason)
            | Just (Array ds) <- [objField env "decisions"]
            , d <- toList ds
            , Just (String nm) <- [objField d "name"]
            , Just (Bool analysed) <- [objField d "analysed"]
            , let reason = case objField d "reason" of
                    Just (String r) -> r
                    _ -> ""
            ]
      case reasons of
        [(nm, analysed, reason)] -> do
          nm `shouldBe` "`flag is set`"
          analysed `shouldBe` False
          reason `shouldSatisfy` T.isInfixOf "not broken down"
        other -> expectationFailure ("expected one decision, got " ++ show other)

    it "records a non-boolean DECIDE as skipped, never as clean" $ do
      env <- jsonEnvelope bin ["verify", nlgRegcfSource, "--format", "json"]
      case objField env "summary" >>= (`objField` "skipped") of
        Just (Number n) -> n `shouldSatisfy` (> 0)
        other -> expectationFailure ("expected summary.skipped, got " ++ show other)

    -- The third category, and the reason it is a NUMBER. `analysed + skipped`
    -- does not total the file: a WHERE-local definition is a DECIDE and the
    -- ladder's entry point does not descend into one, so neither does this. An
    -- exclusion nobody can size is an exclusion nobody believes — and a
    -- hand-count of the Reg CF source got it wrong in exactly that way (5 and
    -- 0 by grep, against the AST's 5 and 2).
    it "counts the WHERE-nested decisions it did not visit" $ do
      env <- jsonEnvelope bin ["verify", verifyNestedFixture, "--format", "json"]
      case objField env "summary" >>= (`objField` "nestedNotVisited") of
        Just (Number n) -> n `shouldBe` 1
        other -> expectationFailure ("expected summary.nestedNotVisited, got " ++ show other)

    -- A rule written as DECIDE clauses is compiled to a CONSIDER and a LET for
    -- the clauses after the first. No drafter wrote that LET, and verify reads
    -- the group as the CONSIDER with the LET read through, so it is not a
    -- decision left unvisited; a WHERE the drafter wrote inside a clause is.
    it "does not count what a clause group is compiled to as WHERE-nested decisions" $ do
      let nestedLine = "nested in a WHERE clause were NOT visited" :: String
          nestedCount fixture = do
            env <- jsonEnvelope bin ["verify", fixture, "--format", "json"]
            pure (objField env "summary" >>= (`objField` "nestedNotVisited"))
      -- three clauses, nothing the drafter nested
      Output _ groupText _ <- runL4 bin ["verify", verifyClauseGroupFixture]
      groupText `shouldSatisfy` (not . (nestedLine `isInfixOf`))
      nestedCount verifyClauseGroupFixture `shouldReturn` Just (Number 0)
      -- three clauses, one WHERE the drafter wrote inside the second
      Output _ whereText _ <- runL4 bin ["verify", verifyClauseGroupWhereFixture]
      whereText `shouldSatisfy` (("1 further decision(s) " <> nestedLine) `isInfixOf`)
      nestedCount verifyClauseGroupWhereFixture `shouldReturn` Just (Number 1)
      -- a hand-written WHERE-nested DECIDE outside any clause group
      Output _ handText _ <- runL4 bin ["verify", verifyNestedFixture]
      handText `shouldSatisfy` (("1 further decision(s) " <> nestedLine) `isInfixOf`)

    -- This test used to assert the OPPOSITE, as a tripwire: "a future change
    -- which starts descending announces itself here rather than by silently
    -- altering what a clean run means". It announced itself, and the change was
    -- the right one (specs/todo/WHERE-INLINING-SPEC.md), so the assertion is
    -- inverted rather than deleted — the tripwire did its job and the new
    -- behaviour deserves the same guard the old one had.
    --
    -- The nested body is `y AND NOT y`, and `the outer one` is `x AND` it. The
    -- pass substitutes the zero-arity binding before analysis, so the whole
    -- decision is unsatisfiable and says so. Note this is NOT descent: the
    -- inner definition is still not analysed as a decision of its own, which is
    -- why the count above is unchanged.
    it "reports a contradiction that a WHERE clause used to hide" $ do
      Output code sout _ <- runL4 bin ["verify", verifyNestedFixture, "--format", "json"]
      code `shouldBe` ExitFailure 1
      sout `shouldSatisfy` ("unsat" `isInfixOf`)

    -- Referential transparency. Four spellings of `m AND NOT m`, three of which
    -- put a limb behind a local name; all four must report the contradiction,
    -- because they are the same rule. `parameterised` was the control while a
    -- binding that takes arguments stayed opaque; it is read through now (beta
    -- reduction, WHERE-INLINING-SPEC.md §9) and is unsat like the rest. The
    -- control is `parameterised, consistent`, which must stay clean — it is what
    -- a substitution that dropped its arguments would falsely report.
    it "analyses a rule the same however its limbs are named" $ do
      env <- jsonEnvelope bin ["verify", verifyWhereTransparencyFixture, "--format", "json"]
      let unsats =
            [ nm
            | Just (Array ds) <- [objField env "decisions"]
            , d <- toList ds
            , Just (String nm) <- [objField d "name"]
            , Just (Array fs) <- [objField d "findings"]
            , any (\ f -> objField f "kind" == Just (String "unsat")) (toList fs)
            ]
      sort unsats `shouldBe`
        sort ["flat", "`behind a where`", "`behind a let`", "`behind two hops`", "parameterised"]

    -- Termination, not correctness: a cycle among local bindings must be
    -- detected rather than substituted. A regression here hangs the suite.
    it "terminates on recursive and mutually recursive local bindings" $ do
      Output code _ _ <- runL4 bin ["verify", verifyWhereRecursiveFixture, "--format", "json"]
      code `shouldBe` ExitSuccess

    -- An atomId is the hash of a leaf's term (R3). Unfolding `f a` and `f b` makes
    -- two copies of a recursive WHERE local that keep its one name; keyed by the
    -- name alone they were one atom, and a satisfiable rule was reported
    -- unsatisfiable. `same` is the control: its two copies are one proposition.
    it "keeps two read-through copies of a recursive local apart, and joins two that are one" $ do
      env <- jsonEnvelope bin ["verify", verifyRecursiveLocalCopiesFixture, "--format", "json"]
      let found = findingsByDecision env
      lookup "top" found `shouldBe` Just []
      lookup "same" found `shouldBe` Just ["unsat"]

    -- A RECALL is not a function of its operands, so two occurrences of one RECALL
    -- term on either side of a RECORD are two atoms (C1's `fresh`).
    it "does not join two ledger reads that a RECORD between them can tell apart" $ do
      env <- jsonEnvelope bin ["verify", verifyLedgerReadsFixture, "--format", "json"]
      lookup "top" (findingsByDecision env) `shouldBe` Just []

    -- `p's adult` and `adult p` are one field read, so one atom (smucclaw/l4-ide#1033).
    it "joins a field read and the same read written as its selector applied" $ do
      env <- jsonEnvelope bin ["verify", verifyFieldReadsFixture, "--format", "json"]
      let found = findingsByDecision env
      lookup "`either spelling contradicts`" found `shouldBe` Just ["unsat"]
      lookup "`two people`" found `shouldBe` Just []
      lookup "`computed, projection first`" found `shouldBe` Just ["unsat"]
      lookup "`computed, projection only`" found `shouldBe` Just ["unsat"]
      lookup "`ledger by projection`" found `shouldBe` Just []

    -- Reading through calls. `the arrow is broken` asks for an exception and the
    -- offence it defeats at once; with calls as opaque leaves that was two
    -- unrelated atoms and no finding. Its twin over an offence that forgets the
    -- exception is the control, and must stay clean: before this change the two
    -- could not be told apart, which is the whole defect.
    it "finds a contradiction that only appears once calls are read through" $ do
      env <- jsonEnvelope bin ["verify", verifyUnfoldCallsFixture, "--format", "json"]
      let found = findingsByDecision env
      lookup "`the arrow is broken`" found `shouldBe` Just ["unsat"]
      lookup "`the arrow is broken in the bad encoding`" found `shouldBe` Just []
      case objField env "summary" >>= (`objField` "callsReadThrough") of
        Just (Number n) -> n `shouldSatisfy` (> 0)
        other -> expectationFailure ("expected summary.callsReadThrough, got " ++ show other)

    -- A call written with named arguments is read through like a positional one
    -- (smucclaw/l4-ide#1033); before, it stayed an opaque atom.
    it "reads through a call written with named arguments" $ do
      env <- jsonEnvelope bin ["verify", verifyUnfoldNamedCallsFixture, "--format", "json"]
      let found = findingsByDecision env
      lookup "`named and negated`" found `shouldBe` Just ["unsat"]
      lookup "`named and narrower`" found `shouldBe` Just []

    -- Across an import, where the rules' return types are INFERRED: the imported
    -- bodies must be zonked with their own module's substitution before they can
    -- be recognised as boolean. Without that this finding is silently missed.
    it "reads through calls to rules in an imported module" $ do
      env <- jsonEnvelope bin ["verify", verifyUnfoldImportsFixture, "--format", "json"]
      lookup "`the arrow is broken across an import`" (findingsByDecision env)
        `shouldBe` Just ["unsat"]

    -- A call whose meaning is too large to draw stays an opaque leaf. The rule
    -- is still ANALYSED, every other call is still read through, and the one
    -- left opaque is NAMED — on its rule and in the summary. What is lost is only
    -- what that call would have shown: here, the contradiction.
    it "leaves a call opaque, and names it, when its meaning is too large" $ do
      env <- jsonEnvelope bin ["verify", verifyUnfoldCallsFixture, "--format", "json", "--max-nodes", "5"]
      case objField env "summary" of
        Just summ -> do
          objField summ "analysed" `shouldBe` Just (Number 5)
          objField summ "callsLeftOpaque" `shouldBe` Just (Number 1)
        Nothing -> expectationFailure "expected a summary"
      lookup "`the arrow is broken`" (findingsByDecision env) `shouldBe` Just []
      Output _ sout _ <- runL4 bin ["verify", verifyUnfoldCallsFixture, "--max-nodes", "5"]
      sout `shouldSatisfy` ("call left as a leaf: `the offence is made out`" `isInfixOf`)

    -- Termination: a recursive rule is never unfolded. Also a soundness guard: a
    -- compound leaf's variable id once collided with a bare input's unique, so
    -- `all hold xs AND b` read as ONE atom and both conjuncts were reported as
    -- vacuous. It must be clean.
    it "terminates on a recursive rule, and invents no finding around it" $ do
      Output code sout _ <- runL4 bin ["verify", verifyUnfoldRecursiveFixture, "--format", "json"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("\"findings\":0" `isInfixOf`)

    -- The corpus figure the p8-verify receipt now carries.
    it "reports the Reg CF corpus's own nested count" $ do
      env <- jsonEnvelope bin ["verify", nlgRegcfSource, "--format", "json"]
      case objField env "summary" >>= (`objField` "nestedNotVisited") of
        Just (Number n) -> n `shouldBe` 5
        other -> expectationFailure ("expected summary.nestedNotVisited, got " ++ show other)

    -- A rule that may refuse is analysed as any other, and MARKED. `l4 verify`
    -- reads a REFUSE as one opaque leaf, so `combo`, which can only refuse or be
    -- FALSE, used to be listed with "no propositional findings", as a rule with
    -- nothing wrong with it would be. It is now listed as one that may refuse,
    -- with the reason, and counted in summary.mayRefuse. `eligible`, which `combo`
    -- calls and which has no refusal in reach, is the control. The marked rule
    -- leaves the exit status alone unless --fail-on-may-refuse is given (REFUSES,
    -- option D, accepted by Meng 2026-12-26; the option's name is decided by
    -- Claude 2026-12-26, pending Meng's review).
    it "marks a rule that can only refuse or be FALSE, and does not list it as clean" $ do
      Output code text0 serr <- runL4 bin ["verify", verifyRefuseFixture]
      let text = filter (/= '\r') text0
      unless (code == ExitSuccess) $
        expectationFailure ("expected exit 0, got " ++ show code ++ "\n" ++ text ++ serr)
      outLines text0 `shouldSatisfy`
        ([ "combo  (2 atoms, 4 ladder nodes, 1 call(s) read through) \8212 MAY REFUSE; no propositional findings where it answers"
         , "    may refuse with: \"minors are not modelled\"" ] `isInfixOf`)
      text `shouldSatisfy` (not . ("combo  (2 atoms, 4 ladder nodes, 1 call(s) read through) \8212 no propositional findings" `isInfixOf`))
      outLines text0 `shouldSatisfy` ("eligible  (1 atoms, 1 ladder nodes) \8212 no propositional findings" `elem`)
      outLines text0 `shouldSatisfy`
        ([ "2 decision(s) analysed, 0 skipped, 0 finding(s)."
         , "  1 decision(s) may refuse: each is marked above with its reasons, and none is reported as clean." ] `isInfixOf`)
      env <- jsonEnvelope bin ["verify", verifyRefuseFixture, "--format", "json"]
      mayRefuseByDecision env `shouldBe` [("combo", ["minors are not modelled"])]
      case [d | (nm, d) <- decisionObjects env, nm == "combo"] of
        [d] -> do
          objField d "analysed" `shouldBe` Just (Bool True)
          objField d "mayRefuse" `shouldBe` Just (Bool True)
          objField d "findings" `shouldBe` Just (Array mempty)
        other -> expectationFailure ("expected one entry for combo, got " ++ show (length other))
      [isJust (objField d "mayRefuse") | (nm, d) <- decisionObjects env, nm == "eligible"] `shouldBe` [False]
      objField env "ok" `shouldBe` Just (Bool True)
      objField env "failOnMayRefuse" `shouldBe` Just (Bool False)
      case objField env "summary" of
        Just summ -> do
          objField summ "decisions" `shouldBe` Just (Number 2)
          objField summ "analysed" `shouldBe` Just (Number 2)
          objField summ "skipped" `shouldBe` Just (Number 0)
          objField summ "findings" `shouldBe` Just (Number 0)
          objField summ "mayRefuse" `shouldBe` Just (Number 1)
        Nothing -> expectationFailure "expected a summary"
      -- `--decision` picks which rules are looked at, marked ones included.
      only <- jsonEnvelope bin ["verify", verifyRefuseFixture, "--format", "json", "--decision", "eligible"]
      mayRefuseByDecision only `shouldBe` []
      (objField only "summary" >>= (`objField` "mayRefuse")) `shouldBe` Just (Number 0)

    -- The switch makes a rule that may refuse fail the run, as a finding does:
    -- exit 1, and ok false. Where nothing may refuse it changes nothing.
    it "fails on a rule that may refuse, with --fail-on-may-refuse, and only then" $ do
      Output code text0 _ <- runL4 bin ["verify", "--fail-on-may-refuse", verifyRefuseFixture]
      code `shouldBe` ExitFailure 1
      outLines text0 `shouldSatisfy`
        any ("none is reported as clean. --fail-on-may-refuse is set, so the run fails." `isSuffixOf`)
      env <- jsonEnvelope bin ["verify", "--fail-on-may-refuse", verifyRefuseFixture, "--format", "json"]
      objField env "ok" `shouldBe` Just (Bool False)
      objField env "failOnMayRefuse" `shouldBe` Just (Bool True)
      -- the findings are what they were: a rule that may refuse is a mark, not a finding
      (objField env "summary" >>= (`objField` "findings")) `shouldBe` Just (Number 0)
      Output cleanCode cleanText _ <- runL4 bin ["verify", "--fail-on-may-refuse", verifyCleanFixture]
      cleanCode `shouldBe` ExitSuccess
      filter (/= '\r') cleanText `shouldSatisfy` (not . ("is set, so the run fails" `isInfixOf`))
      -- a TBD-only rule is no rule that may refuse
      Output tbdCode _ _ <- runL4 bin ["verify", "--fail-on-may-refuse", verifyRefuseTbdOnlyFixture]
      tbdCode `shouldBe` ExitSuccess

    -- The reasons are those of every REFUSE that evaluating the rule may reach:
    -- one on one path only, one in a local definition, in a BRANCH or a LET, and
    -- two of them, each listed. The rule is analysed, so a finding in it, were
    -- there one, would be reported.
    it "marks a rule that refuses on one path only, in a BRANCH, in a WHERE or a LET, or twice" $ do
      env <- jsonEnvelope bin ["verify", verifyRefuseOnePathFixture, "--format", "json"]
      mayRefuseByDecision env `shouldBe`
        [ ("`refuses on one path`", ["the rule does not say what happens when y is false"])
        , ("`refuses in a local definition`", ["the rest is not modelled"])
        , ("`refuses twice`", ["the first reason", "the second reason"])
        , ("`refuses in a BRANCH`", ["no row of the branch applies"])
        , ("`refuses in a LET`", ["the rest is not modelled, in a LET"])
        ]
      Output _ text0 _ <- runL4 bin ["verify", verifyRefuseOnePathFixture]
      outLines text0 `shouldSatisfy`
        ([ "    may refuse with: \"the first reason\""
         , "    may refuse with: \"the second reason\"" ] `isInfixOf`)
      case objField env "summary" of
        Just summ -> do
          objField summ "analysed" `shouldBe` Just (Number 5)
          objField summ "skipped" `shouldBe` Just (Number 0)
          objField summ "mayRefuse" `shouldBe` Just (Number 5)
        Nothing -> expectationFailure "expected a summary"

    -- A rule that only READS a rule that refuses has no REFUSE written in it,
    -- but evaluating it forces the one that does, so it may refuse too, with
    -- that reason; and so does a rule that reads that one.
    it "marks a rule that only reads a rule that refuses, however many steps away" $ do
      env <- jsonEnvelope bin ["verify", verifyRefuseCallsFixture, "--format", "json"]
      mayRefuseByDecision env `shouldBe`
        [ ("`the exception is modelled`", ["the exception is not modelled yet"])
        , ("`reads the refusal`", ["the exception is not modelled yet"])
        , ("`reads the rule that reads the refusal`", ["the exception is not modelled yet"])
        ]
      (objField env "summary" >>= (`objField` "analysed")) `shouldBe` Just (Number 3)

    -- The refusal may be in another file. A call to an imported rule with no
    -- refusal in reach is not marked. The prelude's TBD, which refuses, is set
    -- apart by ruling R7: a rule whose only refusal in reach is TBD is not
    -- marked, and is warned of; one with another refusal in reach is marked, and
    -- its reasons do not list TBD.
    it "marks a rule whose refusal is reached through an import, and sets the prelude's TBD apart (R7)" $ do
      env <- jsonEnvelope bin ["verify", verifyRefuseImportsFixture, "--format", "json"]
      mayRefuseByDecision env `shouldBe`
        [ ("`reads an imported refusal`", ["the age limit is not modelled"])
        , ("`reads TBD and a refusal`", ["the age limit is not modelled"])
        ]
      lookup "`reads a plain import`" (findingsByDecision env) `shouldBe` Just []
      lookup "`reads TBD`" (findingsByDecision env) `shouldBe` Just []
      -- Both rules that reach TBD are warned of, the marked one too.
      placeholdersByDecision env `shouldBe`
        [ ("`reads TBD`", [tbdReason]), ("`reads TBD and a refusal`", [tbdReason]) ]
      case objField env "summary" of
        Just summ -> do
          objField summ "analysed" `shouldBe` Just (Number 4)
          objField summ "mayRefuse" `shouldBe` Just (Number 2)
          objField summ "placeholders" `shouldBe` Just (Number 2)
        Nothing -> expectationFailure "expected a summary"
      -- The text warns separately, and counts the warnings in the summary.
      Output _ text0 _ <- runL4 bin ["verify", verifyRefuseImportsFixture]
      let text = filter (/= '\r') text0
      length (filter ("    warning: reaches a placeholder (TBD), which refuses with \"TBD: this rule has not been written yet\"" `isInfixOf`) (lines text))
        `shouldBe` 2
      text `shouldSatisfy`
        ("TBD, the placeholder for a rule not yet written, is reached by 2 of the decision(s) above; each is named there." `isInfixOf`)
      outLines text0 `shouldSatisfy`
        ([ "`reads TBD`  (2 atoms, 3 ladder nodes) \8212 no propositional findings"
         , "    warning: reaches a placeholder (TBD), which refuses with \"TBD: this rule has not been written yet\"" ] `isInfixOf`)

    -- R7 sets apart the prelude's TBD, found by where it is defined: a TBD of the
    -- file's own, and a REFUSE that says what the prelude's TBD says, are
    -- refusals like any other, and the rules that reach them are marked.
    it "marks a rule that reaches a TBD of the file's own, or a REFUSE worded like the prelude's" $ do
      env <- jsonEnvelope bin ["verify", verifyRefuseOwnTbdFixture, "--format", "json"]
      mayRefuseByDecision env `shouldBe`
        [ ("TBD", ["this TBD is the file's own"])
        , ("`reads its own TBD`", ["this TBD is the file's own"])
        , ("`says what the prelude's TBD says`", ["TBD: this rule has not been written yet"])
        ]
      placeholdersByDecision env `shouldBe` []
      (objField env "summary" >>= (`objField` "placeholders")) `shouldBe` Just (Number 0)

    -- Ruling R7 warns of the prelude's TBD on every decision that reaches it,
    -- whatever becomes of the decision: analysed, through an import or through a
    -- helper in the file; skipped, here a rule that does not return a boolean; or
    -- marked for another refusal, whose reason is then the only one listed.
    it "warns of TBD on every decision that reaches it: analysed, skipped or marked" $ do
      env <- jsonEnvelope bin ["verify", verifyRefuseTbdFixture, "--format", "json"]
      placeholdersByDecision env `shouldBe`
        [ ("`reads TBD through an import`", [tbdReason])
        , ("`the helper`", [tbdReason])
        , ("`reads TBD through a helper`", [tbdReason])
        , ("`a number that reads TBD`", [tbdReason])
        , ("`reads TBD and a refusal in numbers`", [tbdReason])
        ]
      mayRefuseByDecision env `shouldBe` [("`reads TBD and a refusal in numbers`", ["the lib number is not modelled"])]
      case [d | (nm, d) <- decisionObjects env, nm == "`a number that reads TBD`"] of
        [d] -> do
          objField d "analysed" `shouldBe` Just (Bool False)
          objField d "mayRefuse" `shouldBe` Nothing
        other -> expectationFailure ("expected one entry for the number rule, got " ++ show (length other))
      case objField env "summary" of
        Just summ -> do
          objField summ "decisions" `shouldBe` Just (Number 5)
          objField summ "analysed" `shouldBe` Just (Number 4)
          objField summ "skipped" `shouldBe` Just (Number 1)
          objField summ "mayRefuse" `shouldBe` Just (Number 1)
          objField summ "placeholders" `shouldBe` Just (Number 5)
        Nothing -> expectationFailure "expected a summary"
      Output _ text0 _ <- runL4 bin ["verify", verifyRefuseTbdFixture]
      let text = filter (/= '\r') text0
      length (filter ("    warning: reaches a placeholder (TBD)" `isInfixOf`) (lines text)) `shouldBe` 5

    -- TBD is the prelude's when `l4` reads the prelude built into it, or one in a
    -- checkout's jl4-core/libraries; a prelude it loads from another directory is
    -- not recognised, so its TBD is an ordinary refusal and the rule is marked,
    -- with TBD's reason, and not warned of as a placeholder. The same file under
    -- the built-in prelude is the control.
    it "does not recognise a prelude loaded from another directory: its TBD is an ordinary refusal" $
      withSystemTempDirectory "l4-verify-libcopy" \dir -> do
        absDir <- makeAbsolute dir
        let libcopy = absDir </> "libcopy"
        createDirectoryIfMissing True libcopy
        copyFile (".." </> "jl4-core" </> "libraries" </> "prelude.l4") (libcopy </> "prelude.l4")
        copyFile verifyRefuseTbdOnlyFixture (absDir </> "tbd-only.l4")
        parentEnv <- getEnvironment
        let copyEnv = ("JL4_LIBRARY_PATH", libcopy) : filter ((/= "JL4_LIBRARY_PATH") . fst) parentEnv
            builtInEnv = filter ((/= "JL4_LIBRARY_PATH") . fst) parentEnv
            decode out = case eitherDecode (BSL8.fromStrict (TE.encodeUtf8 (T.pack out))) of
              Right v -> pure v
              Left err -> expectationFailure ("JSON parse failed: " ++ err ++ "\nstdout:\n" ++ out) >> error "unreachable"
        Output _ copied _ <- runL4WithEnv (Just copyEnv) bin ["verify", absDir </> "tbd-only.l4", "--format", "json"]
        envCopy <- decode copied
        mayRefuseByDecision envCopy `shouldBe` [("`reads TBD`", [tbdReason])]
        placeholdersByDecision envCopy `shouldBe` []
        Output _ builtIn _ <- runL4WithEnv (Just builtInEnv) bin ["verify", absDir </> "tbd-only.l4", "--format", "json"]
        envBuiltIn <- decode builtIn
        mayRefuseByDecision envBuiltIn `shouldBe` []
        placeholdersByDecision envBuiltIn `shouldBe` [("`reads TBD`", [tbdReason])]
        lookup "`reads TBD`" (findingsByDecision envBuiltIn) `shouldBe` Just []

    -- A rule that is not analysed keeps the reason it was not, and is marked all
    -- the same if it may refuse, with its reasons: the ruling's switch is about a
    -- rule that may refuse, which is read off what is written, and not about
    -- whether `l4 verify` could analyse it, so a rule that grows past
    -- --max-nodes, or is written as clauses it cannot break down, must not turn
    -- the switch off (decided by Claude 2026-12-26, pending Meng's review).
    it "marks a rule that may refuse and is not analysed, and keeps the reason it was not" $ do
      let entryOf nm env = case [d | (n, d) <- decisionObjects env, n == nm] of
            [d] -> d
            other -> error ("expected one entry for " ++ nm ++ ", got " ++ show (length other))
          reasonOf d = case objField d "reason" of
            Just (String t) -> T.unpack t
            _ -> ""
      big <- jsonEnvelope bin ["verify", verifyRefuseFixture, "--format", "json", "--max-nodes", "2"]
      mayRefuseByDecision big `shouldBe` [("combo", ["minors are not modelled"])]
      objField (entryOf "combo" big) "analysed" `shouldBe` Just (Bool False)
      reasonOf (entryOf "combo" big) `shouldSatisfy` ("exceeds --max-nodes=2" `isInfixOf`)
      objField (entryOf "eligible" big) "analysed" `shouldBe` Just (Bool True)
      case objField big "summary" of
        Just summ -> do
          objField summ "analysed" `shouldBe` Just (Number 1)
          objField summ "skipped" `shouldBe` Just (Number 1)
          objField summ "mayRefuse" `shouldBe` Just (Number 1)
        Nothing -> expectationFailure "expected a summary"
      Output _ bigText _ <- runL4 bin ["verify", "--max-nodes", "2", verifyRefuseFixture]
      let bigLines = outLines bigText
      case break ("combo  \8212 NOT ANALYSED: ladder exceeds --max-nodes=2" `isPrefixOf`) bigLines of
        (_, _ : next : _) -> next `shouldBe` "    may refuse with: \"minors are not modelled\""
        _ -> expectationFailure ("no NOT ANALYSED line for combo in\n" ++ unlines bigLines)
      bigLines `shouldSatisfy`
        ("  1 decision(s) may refuse: each is marked above with its reasons, and none is reported as clean." `elem`)
      clauses <- jsonEnvelope bin ["verify", verifyRefuseClausesFixture, "--format", "json"]
      mayRefuseByDecision clauses `shouldBe` [("`flag is set`", ["an unset flag is not modelled"])]
      objField (entryOf "`flag is set`" clauses) "analysed" `shouldBe` Just (Bool False)
      reasonOf (entryOf "`flag is set`" clauses) `shouldSatisfy` ("not broken down into questions" `isInfixOf`)
      -- one that does not return a boolean, and the control that refuses nowhere
      nums <- jsonEnvelope bin ["verify", verifyRefuseNumberFixture, "--format", "json"]
      mayRefuseByDecision nums `shouldBe` [("`a number that may refuse`", ["there is no number then"])]
      reasonOf (entryOf "`a number that may refuse`" nums) `shouldSatisfy` ("returns a boolean" `isInfixOf`)
      objField (entryOf "`a number`" nums) "mayRefuse" `shouldBe` Nothing

    -- ... and the switch fails on each of them, which it would not if the mark
    -- waited for the analysis. None has a finding, so each exits 0 without it.
    it "fails on a rule that may refuse and is not analysed, with --fail-on-may-refuse" $ do
      forM_ [ ["--max-nodes", "2", verifyRefuseFixture], [verifyRefuseClausesFixture], [verifyRefuseNumberFixture] ] \args -> do
        Output plain _ _ <- runL4 bin (["verify"] ++ args)
        (args, plain) `shouldBe` (args, ExitSuccess)
        Output strict strictText _ <- runL4 bin (["verify", "--fail-on-may-refuse"] ++ args)
        (args, strict) `shouldBe` (args, ExitFailure 1)
        outLines strictText `shouldSatisfy`
          any ("--fail-on-may-refuse is set, so the run fails." `isSuffixOf`)
        env <- jsonEnvelope bin (["verify", "--fail-on-may-refuse", "--format", "json"] ++ args)
        objField env "ok" `shouldBe` Just (Bool False)

    -- A refusal two imports away. The file imports `verify-refuse-mid`, which
    -- imports `verify-refuse-lib`, where the REFUSE is: no module the file imports
    -- writes one, so a rule is marked only if the modules read are every module
    -- reached, and not only the ones imported directly.
    it "marks a rule whose refusal is two imports away" $ do
      env <- jsonEnvelope bin ["verify", verifyRefuseTwoHopFixture, "--format", "json"]
      mayRefuseByDecision env `shouldBe`
        [ ("`reads the age limit, two imports away`", ["the age limit is not modelled"]) ]
      lookup "`reads the plain rule, two imports away`" (findingsByDecision env) `shouldBe` Just []
      case objField env "summary" of
        Just summ -> do
          objField summ "analysed" `shouldBe` Just (Number 2)
          objField summ "mayRefuse" `shouldBe` Just (Number 1)
        Nothing -> expectationFailure "expected a summary"

    -- A message with a double quote, a backslash and a line break is shown in the
    -- text the way a string literal is written, so the line stays one line; the
    -- JSON `refusals` hold it as it is.
    it "shows a refusal message that holds a quote or a line break as a string literal" $ do
      Output _ text0 _ <- runL4 bin ["verify", verifyRefuseQuotedFixture]
      outLines text0 `shouldSatisfy`
        ("    may refuse with: \"say \\\"no\\\" to 5\\\\6\\nthen stop\"" `elem`)
      env <- jsonEnvelope bin ["verify", verifyRefuseQuotedFixture, "--format", "json"]
      let message = T.unpack (T.intercalate (T.singleton '\n') [T.pack "say \"no\" to 5\\6", T.pack "then stop"])
      mayRefuseByDecision env `shouldBe` [("`a message with a quote`", [message])]

    -- The control: no refusal in the file, so nothing is marked, the report says
    -- nothing of refusing, and the finding on the contradiction is still reported
    -- with its exit code. It reads the same before this change and after.
    it "marks nothing, and reports as before, where no refusal is in reach" $ do
      Output code text0 _ <- runL4 bin ["verify", verifyRefuseNoneFixture]
      code `shouldBe` ExitFailure 1
      -- The report, not the bound printed under it, which says what the mark is.
      let report = unlines (takeWhile (not . ("WHAT A CLEAN RUN PROVES" `isPrefixOf`)) (lines (filter (/= '\r') text0)))
      report `shouldSatisfy` (not . ("may refuse" `isInfixOf`))
      report `shouldSatisfy` (not . ("MAY REFUSE" `isInfixOf`))
      env <- jsonEnvelope bin ["verify", verifyRefuseNoneFixture, "--format", "json"]
      mayRefuseByDecision env `shouldBe` []
      lookup "`a requirement nobody can meet`" (findingsByDecision env) `shouldBe` Just ["unsat"]
      lookup "`a rule with nothing wrong`" (findingsByDecision env) `shouldBe` Just []
      case objField env "summary" of
        Just summ -> do
          objField summ "analysed" `shouldBe` Just (Number 2)
          objField summ "skipped" `shouldBe` Just (Number 0)
          objField summ "mayRefuse" `shouldBe` Just (Number 0)
        Nothing -> expectationFailure "expected a summary"

    -- A marked rule does not hide the findings of the rules beside it, and the
    -- exit code is theirs alone. A rule that is not analysed for another reason,
    -- here one that does not return a boolean, keeps that reason, and is marked.
    it "keeps the findings of the rules beside a marked one, and exits on those alone" $ do
      Output code _ _ <- runL4 bin ["verify", verifyRefuseMixedFixture]
      code `shouldBe` ExitFailure 1
      env <- jsonEnvelope bin ["verify", verifyRefuseMixedFixture, "--format", "json"]
      mayRefuseByDecision env `shouldBe`
        [ ("`may refuse`", ["this is not modelled"])
        , ("`a number that may refuse`", ["there is no number then"])
        ]
      lookup "`nobody can meet this`" (findingsByDecision env) `shouldBe` Just ["unsat"]
      lookup "`may refuse`" (findingsByDecision env) `shouldBe` Just []
      case [d | (nm, d) <- decisionObjects env, nm == "`a number that may refuse`"] of
        [d] -> do
          objField d "analysed" `shouldBe` Just (Bool False)
          objField d "mayRefuse" `shouldBe` Just (Bool True)
          objField d "reason" `shouldSatisfy` \r -> case r of
            Just (String t) -> "returns a boolean" `T.isInfixOf` t
            _ -> False
        other -> expectationFailure ("expected one entry for the number rule, got " ++ show (length other))
      case objField env "summary" of
        Just summ -> do
          objField summ "decisions" `shouldBe` Just (Number 3)
          objField summ "analysed" `shouldBe` Just (Number 2)
          objField summ "skipped" `shouldBe` Just (Number 1)
          objField summ "mayRefuse" `shouldBe` Just (Number 2)
          objField summ "findings" `shouldBe` Just (Number 1)
        Nothing -> expectationFailure "expected a summary"

    -- A finding in a rule that may refuse is reported exactly as it would be
    -- anywhere, and the rule is marked as well. The same contradiction in a rule
    -- with nothing to refuse is reported and not marked.
    it "reports a finding in a rule that may refuse, and marks the rule" $ do
      Output code text0 _ <- runL4 bin ["verify", verifyRefuseContradictionFixture]
      code `shouldBe` ExitFailure 1
      outLines text0 `shouldSatisfy`
        ([ "`needs y and not y`  (3 atoms, 7 ladder nodes) \8212 MAY REFUSE; 1 finding(s)"
         , "    may refuse with: \"z is not modelled\""
         , "    [unsat] at body" ] `isInfixOf`)
      outLines text0 `shouldSatisfy`
        ([ "`needs y and not y, no refusal`  (2 atoms, 5 ladder nodes) \8212 1 finding(s)"
         , "    [unsat] at body" ] `isInfixOf`)
      env <- jsonEnvelope bin ["verify", verifyRefuseContradictionFixture, "--format", "json"]
      lookup "`needs y and not y`" (findingsByDecision env) `shouldBe` Just ["unsat"]
      lookup "`needs y and not y, no refusal`" (findingsByDecision env) `shouldBe` Just ["unsat"]
      mayRefuseByDecision env `shouldBe` [("`needs y and not y`", ["z is not modelled"])]
      objField env "ok" `shouldBe` Just (Bool False)

    -- A rule that writes a date with YMD may refuse, even where the date is
    -- valid, because daydate's YMD refuses an out-of-range month or day and this
    -- reads what is written. It is still analysed (the contradiction in the
    -- second rule is found) and marked; a rule with no date is not.
    it "analyses and marks a rule that writes a date with YMD, valid or not" $ do
      env <- jsonEnvelope bin ["verify", verifyRefuseYmdFixture, "--format", "json"]
      mayRefuseByDecision env `shouldBe`
        [ ("dated", ["YMD refused an out-of-range month or day"])
        , ("`dated and contradictory`", ["YMD refused an out-of-range month or day"])
        ]
      lookup "dated" (findingsByDecision env) `shouldBe` Just []
      lookup "`dated and contradictory`" (findingsByDecision env) `shouldBe` Just ["unsat"]
      lookup "`without a date`" (findingsByDecision env) `shouldBe` Just []
      case objField env "summary" of
        Just summ -> do
          objField summ "analysed" `shouldBe` Just (Number 3)
          objField summ "skipped" `shouldBe` Just (Number 0)
          objField summ "mayRefuse" `shouldBe` Just (Number 2)
        Nothing -> expectationFailure "expected a summary"

    -- A finding says what a rule does, and for a rule that may refuse it holds
    -- where the rule answers: deleting a condition can change when the rule
    -- refuses, and a refusal can come where the rule is thought to evaluate to
    -- TRUE, or to leave everyone in breach. So the seven findings that say so are
    -- worded "where the rule answers, ", each pinned here by its exact message.
    -- The control, the same entailed condition in a rule that cannot refuse,
    -- keeps the wording it had.
    it "says where the rule answers in the seven findings that say what a rule that may refuse does" $ do
      env <- jsonEnvelope bin ["verify", verifyRefuseAnswersFixture, "--format", "json"]
      let messages nm =
            [ (T.unpack k, T.unpack m)
            | (n, d) <- decisionObjects env, n == nm
            , Just (Array fs) <- [objField d "findings"]
            , f <- toList fs
            , Just (String k) <- [objField f "kind"]
            , Just (String m) <- [objField f "message"]
            ]
          answers = ("where the rule answers, " ++)
      messages "redundant"
        `shouldBe` [("vacuous-guard", "this condition is already entailed by the ones it is conjoined with, so it excludes nothing.")]
      messages "`redundant, may refuse`"
        `shouldBe` [("vacuous-guard", answers "this condition is already entailed by the ones it is conjoined with, so it excludes nothing.")]
      messages "`covered alternative`"
        `shouldBe` [("vacuous-guard", answers "this alternative is already covered by the ones it is joined with, so it admits nothing new.")]
      messages "`dead limb`"
        `shouldBe` [("dead-branch", answers "this limb cannot hold in the context that reaches it; the rule reads identically with it deleted.")]
      messages "`scope entails requirement`"
        `shouldBe` [("unreachable-outcome", answers "the scope already entails the requirement, so nothing within scope can breach it and the requirement adds nothing.")]
      messages "`true for every assignment`"
        `shouldBe` [("unreachable-outcome", answers "the decision is TRUE for every assignment of its atoms, so its FALSE outcome is unreachable and the atoms it names do not affect the answer.")]
      messages "`scope nobody is in`"
        `shouldBe` [("vacuous-guard", answers "the scope of this rule is unsatisfiable, so it reaches nobody and its requirement is never tested. Note the decision still evaluates TRUE \8212 vacuously.")]
      -- the double bind in `always in breach` says what its conditions do, not what
      -- the rule does, and keeps its wording
      messages "`always in breach`"
        `shouldBe` [ ("unreachable-outcome", answers "no case both falls within the scope and meets the requirement: whoever this rule reaches is necessarily in breach.")
                   , ("unsat", "these conditions cannot all hold at once in the context that reaches them \8212 a double bind.") ]
      -- and only a rule that may refuse is worded so
      mayRefuseByDecision env `shouldSatisfy` ((== 7) . length)
      lookup "redundant" (mayRefuseByDecision env) `shouldBe` Nothing

    it "fails on a module that does not typecheck" $
      expectFail bin ["verify", errorFixture]

  -- The file itself checks, but what it imports does not: `l4 check` and
  -- `l4 run` refuse it, and so must each analysis, rather than report on the
  -- file as if the import were not there (main's #938 review, 713546ab2).
  describe "l4 prove, verify and coverage on a file whose imports do not check" $
    forM_ ["prove", "verify", "coverage"] \cmd -> do
      it (cmd <> " exits 1 on a file that imports a file that does not parse") $ do
        Output code sout serr <- runL4 bin [cmd, fixtureDir </> "analysis-imports" </> "unparsed" </> "main.l4"]
        code `shouldBe` ExitFailure 1
        -- it says why: the imported file's parse error, which names that file
        (sout <> serr) `shouldSatisfy` ("helper.l4" `isInfixOf`)
        (sout <> serr) `shouldSatisfy` ("parse/unexpected-PLUS" `isInfixOf`)
        (sout <> serr) `shouldNotSatisfy` ("no SMT solver found" `isInfixOf`)
        (sout <> serr) `shouldNotSatisfy` ("could not be evaluated" `isInfixOf`)
        (sout <> serr) `shouldNotSatisfy` ("BadDependency" `isInfixOf`)

      it (cmd <> " exits 1 on a file that imports a module that does not exist") $ do
        Output code sout serr <- runL4 bin [cmd, fixtureDir </> "analysis-imports" </> "missing" </> "main.l4"]
        code `shouldBe` ExitFailure 1
        (sout <> serr) `shouldSatisfy` ("no such module" `isInfixOf`)
        (sout <> serr) `shouldNotSatisfy` ("no SMT solver found" `isInfixOf`)
        (sout <> serr) `shouldNotSatisfy` ("could not be evaluated" `isInfixOf`)

  OpenFisca.spec bin
  Yscript.spec bin
  RecordUpdate.spec bin
  UnknownNames.spec bin
  Blawx.spec bin
  Docassemble.spec bin
  Catala.spec bin
  Coverage.spec bin
  CoverageDates.spec bin
  CoverageDayNumbers.spec bin
  Explore.spec bin
  RunImported.spec bin
  ArithLayout.spec bin
  HistoryNote.spec bin
  SiblingReads.spec bin
  BreachText.spec bin
  DatedTrace.spec bin
  NumberTraceClock.spec bin
  StampOrder.spec bin
  TraceOrder.spec bin
  WithOverride.spec bin
  DeprecatedTypically.spec bin
  Deploy.spec bin
  Budgets.spec bin
  JsonDecode.spec bin
  Prove.spec bin
  Extensions.spec
  BuildVersion.spec bin
  BuildIdentity.spec
  Ledger.spec bin
  Lint.spec bin
  ListExports.spec bin
  ManyFiles.spec bin
  AllocationBudget.spec bin
  OutputBytes.spec
  where
    for_ xs f = mapM_ f xs


-- | The locations an unresolved-IMPORT diagnostic says it tried, one per entry,
-- as they appear in @l4@'s stderr. Entries are indented under the message and
-- separated by a trailing comma; the embedded-stdlib entry is not a path and is
-- dropped, which is also why a caller cannot just stop reading at it -- it sits
-- at its own rank in the middle of the list.
locationsTried :: String -> [String]
locationsTried serr =
  case break ("I have tried the following locations" `isInfixOf`) (lines serr) of
    (_, [])          -> []
    (_, _hdr : rest) ->
      [ e
      | l <- takeWhile ("    " `isPrefixOf`) rest
      , let e = dropTrailingComma (dropWhile (== ' ') l)
      , not ("the stdlib embedded" `isPrefixOf` e)
      ]
  where
    dropTrailingComma e
      | not (null e), last e == ',' = init e
      | otherwise                   = e

-- | A rule written as clauses that, read through, passes the 20,000-part bound,
-- and a rule that calls it. Each clause tests two MAYBE inputs with patterns that
-- bind a name, which tell the pruning nothing, so every clause draws the ones
-- after it twice: eleven clauses are the fewest that pass the bound.
tooLongCalleeSource :: String
tooLongCalleeSource = unlines $
  ["GIVEN m IS A MAYBE NUMBER", "      k IS A MAYBE NUMBER", "GIVETH A BOOLEAN"]
    <> [ "DECIDE bigrule (JUST x) (JUST y) IS x GREATER THAN " <> show i <> " AND y GREATER THAN " <> show i | i <- [0 .. 10 :: Int] ]
    <> [ "DECIDE bigrule m k IS FALSE", ""
       , "GIVEN p IS A MAYBE NUMBER", "      q IS A MAYBE NUMBER", "      f IS A BOOLEAN", "GIVETH A BOOLEAN"
       , "DECIDE caller p q f IS bigrule p q OR f" ]

-- | The lines of a process's output, without the carriage returns that
-- Windows adds.
outLines :: String -> [String]
outLines = map (filter (/= '\r')) . lines

-- | The reason of the prelude's @TBD@.
tbdReason :: String
tbdReason = "TBD: this rule has not been written yet"

-- | Each decision object in an @l4 verify@ JSON envelope, with its name, in
-- report order.
decisionObjects :: Value -> [(String, Value)]
decisionObjects env =
  [ (T.unpack nm, d)
  | Just (Array ds) <- [objField env "decisions"]
  , d <- toList ds
  , Just (String nm) <- [objField d "name"]
  ]

-- | Each decision of an @l4 verify@ JSON envelope that reaches a placeholder
-- (ruling R7), with the reasons of the placeholders, in report order.
placeholdersByDecision :: Value -> [(String, [String])]
placeholdersByDecision env =
  [ (nm, [T.unpack r | Array rs <- [fromMaybe Null (objField d "placeholders")], String r <- toList rs])
  | (nm, d) <- decisionObjects env
  , isJust (objField d "placeholders")
  ]

-- | Each decision an @l4 verify@ marked as one that may refuse, with the reasons
-- it may refuse with, in report order.
mayRefuseByDecision :: Value -> [(String, [String])]
mayRefuseByDecision env =
  [ (nm, [T.unpack r | Array rs <- [fromMaybe Null (objField d "refusals")], String r <- toList rs])
  | (nm, d) <- decisionObjects env
  , objField d "mayRefuse" == Just (Bool True)
  ]

-- | Each decision in an @l4 verify@ JSON envelope, with the kinds of its
-- findings, in report order. A decision that was not analysed has none.
findingsByDecision :: Value -> [(String, [String])]
findingsByDecision env =
  [ ( T.unpack nm
    , [ T.unpack k
      | Just (Array fs) <- [objField d "findings"]
      , f <- toList fs
      , Just (String k) <- [objField f "kind"]
      ]
    )
  | Just (Array ds) <- [objField env "decisions"]
  , d <- toList ds
  , Just (String nm) <- [objField d "name"]
  ]

-- | Each decision in an @l4 verify@ JSON envelope, with the kind and site of
-- each of its findings, in report order.
findingSitesByDecision :: Value -> [(String, [(String, String)])]
findingSitesByDecision env =
  [ ( T.unpack nm
    , [ (T.unpack k, T.unpack s)
      | Just (Array fs) <- [objField d "findings"]
      , f <- toList fs
      , Just (String k) <- [objField f "kind"]
      , Just (String s) <- [objField f "site"]
      ]
    )
  | Just (Array ds) <- [objField env "decisions"]
  , d <- toList ds
  , Just (String nm) <- [objField d "name"]
  ]

-- | Every finding object in an @l4 verify@ JSON envelope, with the name of its
-- decision.
findingObjectsByDecision :: Value -> [(String, Value)]
findingObjectsByDecision env =
  [ (T.unpack nm, f)
  | Just (Array ds) <- [objField env "decisions"]
  , d <- toList ds
  , Just (String nm) <- [objField d "name"]
  , Just (Array fs) <- [objField d "findings"]
  , f <- toList fs
  ]

-- | The placement table of doc/reference/syntax/nlg.md: each row's number
-- and the cells after it, trimmed.
placementTable :: String -> [(Int, [String])]
placementTable page =
  [ (n, cells)
  | l <- takeWhile ("|" `isPrefixOf`) (drop 1 (dropWhile (not . ("| head shape" `isInfixOf`)) (lines page)))
  , numCell : cells <- [map trim (init (drop 1 (splitOnChar '|' l)))]
  , [(n, "")] <- [reads numCell]
  ]
 where
  trim = dropWhileEnd isSpace . dropWhile isSpace
  splitOnChar c str = case break (== c) str of
    (a, [])       -> [a]
    (a, _ : rest) -> a : splitOnChar c rest

-- | What an `l4 render` cell of that table promises about a row's line.
renderCellHolds :: String -> String -> String -> Bool
renderCellHolds word cell line = case cell of
  -- A sentence that heads a rule starts with a capital (legalese/l4-ide#802),
  -- so the rule's own words are matched whatever their case.
  -- In a rule's own sentence an input of a built-in type reads as a blank,
  -- "[amount]" (legalese/l4-ide#803).
  "sentence"          -> ("row " <> word <> " saw [amount]") `isInfixOf` map toLower line
  "outer sentence"    -> ("row " <> word <> " the rule saw [amount]") `isInfixOf` map toLower line
  "rule's body"       -> "amount is more than" `isInfixOf` line && not (" saw " `isInfixOf` line)
  "gloss in the body" -> "the section's floor" `isInfixOf` line
  _                   -> False

-- | The fixture names its rules `row one` to `row nineteen`.
numberWord :: Int -> String
numberWord n = headOr (show n) (drop (n - 1) ws)
 where
  ws = words "one two three four five six seven eight nine ten eleven twelve \
             \thirteen fourteen fifteen sixteen seventeen eighteen nineteen"

headOr :: a -> [a] -> a
headOr d xs = case xs of
  x : _ -> x
  []    -> d

-- | One step of a REPL session that stays open: a line to send, whose reply is
-- kept, or a change to make on disk before the next line.
data ReplStep = Send String | OnDisk (IO ())

-- | Start @repl@ in @work@ with @args@ and take the steps in turn, sending each
-- line only once the REPL has printed the prompt for it, so that a change on
-- disk falls between two lines of one session, and give back the reply to each
-- line (smucclaw/l4-ide#1099). The REPL's stderr goes to a file in @work@, so
-- that nothing blocks on it. A prompt that does not come within two minutes,
-- or a REPL that ends before it, fails the test with what the REPL printed.
replSession :: FilePath -> FilePath -> [String] -> [ReplStep] -> IO [T.Text]
replSession repl work args steps = snd <$> replSessionWithBanner repl work args steps

-- | 'replSession', with what the REPL printed before its first prompt.
replSessionWithBanner :: FilePath -> FilePath -> [String] -> [ReplStep] -> IO (T.Text, [T.Text])
replSessionWithBanner repl work args steps =
  withFile (work </> "repl-stderr.log") WriteMode \herr ->
    withCreateProcess (proc repl args)
      { std_in = CreatePipe, std_out = CreatePipe, std_err = UseHandle herr, cwd = Just work } \mIn mOut _ ph ->
        case (mIn, mOut) of
          (Just hin, Just hout) -> do
            hSetBinaryMode hout True
            banner <- toPrompt hout "the first prompt"
            replies <- forM steps \case
              OnDisk change -> Nothing <$ change
              Send line -> do
                BS.hPut hin (TE.encodeUtf8 (T.pack (line <> "\n")))
                hFlush hin
                Just <$> toPrompt hout line
            BS.hPut hin ":quit\n" >> hClose hin
            _ <- waitForProcess ph
            pure (banner, [ r | Just r <- replies ])
          _ -> fail "replSession: no pipes to the REPL"
  where
    prompt = "jl4> "
    toPrompt hout what = do
      got <- timeout (120 * 1000000) (readTo hout BS.empty)
      case got of
        Just (Right out) ->
          pure (T.strip (T.filter (/= '\r') (TE.decodeUtf8Lenient (BS.take (BS.length out - BS.length prompt) out))))
        Just (Left out) -> fail ("the REPL ended before the prompt after " <> what <> "; it printed: " <> show out)
        Nothing -> fail ("no prompt within two minutes after " <> what)
    readTo h acc
      | prompt `BS.isSuffixOf` acc = pure (Right acc)
      | otherwise = do
          chunk <- BS.hGetSome h 4096
          if BS.null chunk then pure (Left acc) else readTo h (acc <> chunk)

-- | Whether @reply@ is the REPL's word that the file @name@ is not there,
-- after @prefix@. The REPL names the file by an absolute path made from the
-- folder it runs in, which can be spelled otherwise than the test's own name
-- for it (on macOS a temporary folder under @/var@ is @/private/var@ to the
-- REPL), so only the end of the path is compared.
saysNoFile :: T.Text -> String -> T.Text -> Bool
saysNoFile prefix name reply =
  (prefix <> "there is no file ") `T.isPrefixOf` reply && T.pack name `T.isSuffixOf` reply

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
