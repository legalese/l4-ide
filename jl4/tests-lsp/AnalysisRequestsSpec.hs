-- | The analysis requests (@l4/verify@, @l4/coverage@, @l4/prove@,
-- @l4/obligations@) as a client
-- meets them: a cancelled one stops, solver and all; a solver is stopped at
-- the request's timeout; no more run at once than @--max-analyses@ allows,
-- the rest waiting their turn; and a long analysis holds up no other request.
-- The solver is @l4-solver-stub@, a stand-in that jl4.cabal builds for this
-- suite alone, told never to answer, so that an analysis runs for as long as
-- an example needs; it is a program, not a shell script, so these examples run
-- on Windows too.
-- On main, l4-agreement-test holds the reports to the @l4@ commands'; this
-- tree has no such suite. For @l4/verify@ the command and the request are one
-- analysis (@LSP.L4.Analysis.Verify@, decided by Claude 2026-12-26, pending
-- Meng's review), and the last examples of the suite hold the request's report
-- to the command's, on every @verify-*.l4@ file of @tests-cli/fixtures@ and
-- every file of @tests-cli/fixtures/verify@ ('verifyFixtures'); the
-- other inputs of the command's tests (a file with an error, the Reg CF source,
-- sources written to temporary files) are not run here. @l4 coverage@
-- and @l4 prove@ are still a separate implementation from their requests (D1
-- of the sync of 2026-12-19), so those examples run the library's own verdicts
-- with a real z3 instead.
-- A hover on an @#ASSERT@ over an ASSUME is proved the same way, and stops the
-- same way, and so is the Inspector's @l4/proveAssertion@, which gives a
-- verdict again without a solver when an edit leaves the assertion as it was.
module AnalysisRequestsSpec (spec) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Chan (readChan)
import Control.Exception (IOException, evaluate, try)
import Control.Monad (forM_, when)
import Data.Aeson (Value (..), object, (.:), (.:?), (.=))
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as KeyMap
import Data.Aeson.Types (Parser, parseMaybe)
import Data.List (isPrefixOf, isSuffixOf, sort)
import Data.Maybe (fromMaybe)
import qualified Data.Text as Text
import Data.Text (Text)
import qualified Data.Text.Encoding as Text
import qualified Data.Text.IO as Text
import GHC.Clock (getMonotonicTime)
import System.Directory (copyFile, createDirectoryIfMissing, doesDirectoryExist, doesFileExist, exeExtension, findExecutable, listDirectory, makeAbsolute, removeFile)
import System.Environment (lookupEnv)
import System.FilePath ((<.>), (</>))
import System.IO (hClose, hPutStrLn, stderr)
import qualified System.Info as Info
import System.Process (callProcess, getPid, getProcessExitCode, readProcessWithExitCode)
import System.Timeout (timeout)

import Language.LSP.Protocol.Types (Uri, filePathToUri)

import FileCheckedSpec (Server (..), awaitChecked, change, docUri, notify, ofVersion, open, send, withClientUsing, withPageUsing)
import HangupHeard (withHangupHeard)

import Test.Hspec

-- | One assertion for @l4/prove@ to give the solver. It holds, so that the
-- evaluator finds no counterexample where the solver gives no answer.
rules :: Text
rules = "ASSUME `the amount` IS A NUMBER\n\n#ASSERT `the amount` AT LEAST FLOOR `the amount`\n"

-- | For a hover: an assertion over an ASSUME that holds (line 2, from 0), and
-- one the evaluator decides (line 4).
hoverRules :: Text
hoverRules = "ASSUME `the amount` IS A NUMBER\n\n#ASSERT `the amount` PLUS 1 ABOVE `the amount`\n\n#ASSERT 1 PLUS 1 EQUALS 2\n"

-- | Decisions that keep @l4/verify@ busy for seconds: each one flat OR of 400
-- conditions, about 0.9 s each on a 10-core Mac, so twenty take far longer
-- than the tests that cancel them wait. (An OR of eight pairs of conditions was
-- used until #1458 made that shape take a fifth of a second.)
slowRules :: Text
slowRules = Text.unlines (concatMap decision [1 .. 20 :: Int])
 where
  decision n =
    [ "GIVEN " <> Text.intercalate "\n      " [ "c" <> tshow i <> " IS A BOOLEAN" | i <- [1 .. 400 :: Int] ]
    , "GIVETH A BOOLEAN"
    , "DECIDE `rule " <> tshow n <> "` IF"
    , "       " <> Text.intercalate "\n    OR " [ "c" <> tshow i | i <- [1 .. 400 :: Int] ]
    , ""
    ]
  tshow = Text.pack . show

-- | A contract that takes the price as an input.
sale :: Text
sale = Text.unlines
  [ "DECLARE Person IS ONE OF Buyer, Seller"
  , "DECLARE Action IS ONE OF"
  , "  pay HAS amount IS A NUMBER"
  , ""
  , "GIVEN price IS A NUMBER"
  , "GIVETH A DEONTIC Person Action"
  , "`the sale` price MEANS"
  , "  PARTY Buyer"
  , "  MUST pay price"
  , "  WITHIN 7"
  ]

writeSale :: FilePath -> IO ()
writeSale dir = Text.writeFile (dir </> "sale.l4") sale

-- | A server whose z3 never answers a script: it keeps its arguments in
-- @z3.args@ when it starts on one, and then rewrites @z3.alive@ every tenth of
-- a second until it is stopped (or a minute has passed).
withStandInSolver :: [String] -> (Server -> IO a) -> IO a
withStandInSolver = withStubSolver "Hangs"

-- | A server whose z3 answers every script @unsat@, keeping the script in
-- @z3.in@.
withAnsweringSolver :: (Server -> IO a) -> IO a
withAnsweringSolver = withStubSolver "Says \"unsat\" 0" []

-- | A server whose z3 is @l4-solver-stub@, copied to @bin@ in the server's
-- directory: it answers @--version@ at once, and a script as the reply says
-- (a @StubReply@, the type that @l4-solver-stub@ reads, written as 'show'
-- writes it).
withStubSolver :: String -> [String] -> (Server -> IO a) -> IO a
withStubSolver reply args = withClientUsing (stubSolver reply args) (object [])

-- | What a server needs to have that z3, in its directory, and no other solver:
-- a cvc5 on this machine would be asked where the stand-in gives no answer.
stubSolver :: String -> [String] -> FilePath -> IO ([String], [(String, String)])
stubSolver reply args dir = do
  z3 <- standIn dir "z3" reply
  pure (args, [("Z3_EXE", z3), ("CVC5_EXE", ""), ("AXEYUM_EXE", ""), ("PATH", dir </> "bin")])

-- | Put @l4-solver-stub@ in @bin@ in the server's directory under this name, to
-- answer so.
standIn :: FilePath -> String -> String -> IO FilePath
standIn dir name reply = do
  stub <- solverStub
  let bin = dir </> "bin"
      exe = bin </> name <.> exeExtension
  createDirectoryIfMissing True bin
  copyFile stub exe
  writeFile (dir </> name <.> "reply") reply
  pure exe

-- | A server that can find a z3, which answers every script @unsat@, and, where a
-- reply is given for it, an Axeyum on its @PATH@. The client is one that sends its
-- settings when they change, and is not asked for them.
withStubAxeyum :: Maybe String -> (Server -> IO a) -> IO a
withStubAxeyum = withStubAxeyumFor (object [])

withStubAxeyumFor :: Value -> Maybe String -> (Server -> IO a) -> IO a
withStubAxeyumFor capabilities reply = withClientUsing prepared capabilities
 where
  prepared dir = do
    mapM_ (standIn dir "l4-axeyum") reply
    stubSolver "Says \"unsat\" 0" [] dir

-- | The reader's setting @jl4.prove.solver@ is now this.
setSolver :: Server -> Text -> IO ()
setSolver server name = notify server "workspace/didChangeConfiguration" $
  object ["settings" .= object ["jl4" .= solverSetting name]]

-- | The @jl4@ settings of a reader who has that one.
solverSetting :: Text -> Value
solverSetting name = object
  ["prove" .= object ["solver" .= name], "trace" .= object ["server" .= ("off" :: Text)]]

solverStub :: IO FilePath
solverStub = findExecutable "l4-solver-stub" >>= maybe (fail "l4-solver-stub is not on the PATH: run this with cabal test") pure

-- | A server whose z3 is a real one: @Z3_EXE@, else @z3@ on @PATH@. Without
-- one the example is pending, or fails under @Z3_CHECK_REQUIRED=1@, as
-- l4-cli-test's @withZ3@ does.
withRealSolver :: (Server -> IO ()) -> IO ()
withRealSolver body = do
  configured <- lookupEnv "Z3_EXE"
  found <- case configured of
    Just p | not (null p) -> pure (Just p)
    _ -> findExecutable "z3"
  required <- lookupEnv "Z3_CHECK_REQUIRED"
  case found of
    Just z3 -> withClientUsing (\_ -> pure ([], [("Z3_EXE", z3)])) (object []) body
    Nothing
      | required == Just "1" -> expectationFailure "Z3_CHECK_REQUIRED=1, but no z3 was found (set Z3_EXE or put z3 on PATH)"
      | otherwise -> pendingWith "skipped: z3 not found (set Z3_EXE or put z3 on PATH); no verdict was measured"

-- | One #ASSERT that holds and one that does not, over an ASSUME.
assumeVerdicts :: Text
assumeVerdicts = "ASSUME `the amount` IS A NUMBER\n\n#ASSERT `the amount` PLUS 1 ABOVE `the amount`\n\n#ASSERT `the amount` ABOVE 0\n"

-- | The same two, over a section GIVEN, which is how unstable's rules take an
-- input that @l4 prove@ quantifies over.
givenVerdicts :: Text
givenVerdicts = "\xA7 `the rules`\n    GIVEN `the amount` IS A NUMBER\n#ASSERT `the amount` PLUS 1 ABOVE `the amount`\n#ASSERT `the amount` ABOVE 0\n"

-- | A date built from an input: refuted where the year is not a whole number,
-- proved where it is. The safety analysis flags this file's DATE_FROM_DMY,
-- which the lowering encodes, so the library must not refuse it (as
-- @l4 prove@ does not).
dateVerdicts :: Text
dateVerdicts = "\xA7 `the rules`\n    GIVEN y IS A NUMBER\n#ASSERT DATE_YEAR (DATE_FROM_DMY 1 1 y) EQUALS y\n#ASSERT FLOOR y EQUALS y IMPLIES DATE_YEAR (DATE_FROM_DMY 1 1 y) EQUALS y\n"

-- | A rule that refuses on a negative number, with an #ASSERT whose premises
-- keep it from the refusal, and one whose premises do not.
refuseAndMaybe :: Text
refuseAndMaybe = Text.unlines
  [ "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`clamped` n MEANS IF n AT LEAST 0 THEN n ELSE REFUSE \"negative\""
  , ""
  , "\xA7 `Claims`"
  , "    GIVEN n IS A NUMBER"
  , "          m IS A MAYBE NUMBER"
  , "#ASSERT (n AT LEAST 0) IMPLIES (`clamped` n) AT LEAST 0"
  , "#ASSERT (`clamped` n) AT LEAST 0"
  , "#ASSERT (m EQUALS NOTHING) OR NOT (m EQUALS NOTHING)"
  ]

-- | What the hover got wrong while the language server had a prover of its own
-- (legalese/l4-ide#1347): an #ASSERT whose premises no input meets. (The source
-- also had a section GIVEN with a default, which the evaluator decided at that
-- default; the default is gone with TYPICALLY, and so is that half.)
vacuousAssert :: Text
vacuousAssert = Text.unlines
  [ "\xA7 `Claims`"
  , "    GIVEN age IS A NUMBER"
  , "#ASSERT (age GREATER THAN 65 AND age LESS THAN 18) IMPLIES age EQUALS 40"
  ]

-- | A CONSIDER that misses a case, which raises there, and the same with that case
-- refused. The solver is sent the same script for the two.
missedCase, refusedCase :: Text
missedCase = consideringColours []
refusedCase = consideringColours ["    WHEN Blue THEN REFUSE \"no fee is set for blue\""]

consideringColours :: [Text] -> Text
consideringColours more = Text.unlines $
  [ "DECLARE Colour IS ONE OF Red, Green, Blue"
  , "GIVEN c IS A Colour"
  , "GIVETH A NUMBER"
  , "`the fee` c MEANS"
  , "  CONSIDER c"
  , "    WHEN Red THEN 0"
  , "    WHEN Green THEN 5" ] <> more <>
  [ ""
  , "\xA7 `Claims`"
  , "    GIVEN c IS A Colour"
  , "#ASSERT (`the fee` c) AT LEAST 0"
  ]

-- | A type of one's own that takes parameters, read at an instance: the
-- editor's library lowers it through the same core as @l4 prove@ (#1123).
parametricVerdicts :: Text
parametricVerdicts = Text.unlines
  [ "DECLARE Pair a b"
  , "  HAS first  IS A a"
  , "      second IS A b"
  , ""
  , "\xA7 `Claims`"
  , "    GIVEN p IS A Pair OF NUMBER, BOOLEAN"
  , "#ASSERT p's first PLUS 1 ABOVE p's first"
  , "#ASSERT p's first ABOVE 0"
  ]

-- | l4-cli-test's @dates-big-month.l4@: the first #ASSERT holds at every month;
-- the second is false only at a month of a million or more, where the
-- evaluator stops at its limit of recursion depth (or, in the editor, at a
-- budget or at the request's timeout, whichever comes first), so it is
-- unknown, as in @l4 prove@, and not an encoding defect.
bigMonth :: Text
bigMonth = Text.unlines
  [ "IMPORT daydate"
  , ""
  , "\xA7 `Big month`"
  , "    GIVEN m IS A NUMBER"
  , ""
  , "#ASSERT (ISINTEGER m AND m AT LEAST 1) IMPLIES DATE_DAY (Date 1 m 2020) EQUALS 1"
  , ""
  , "#ASSERT (ISINTEGER m AND m AT LEAST 1) IMPLIES (m AT MOST 999999 OR DATE_DAY (Date 1 m 2020) EQUALS 2)"
  ]

-- | Whether the stand-in solver has started on a script, and is waiting,
-- within the seconds: its @z3.alive@ is there.
solverStartsWithin :: Server -> Int -> IO Bool
solverStartsWithin server secs = go (secs * 10)
 where
  go n = do
    started <- doesFileExist (server.root </> "z3.alive")
    if started || n <= 0 then pure started else threadDelay 100_000 >> go (n - 1)

-- | Whether the stand-in solver has stopped, waiting up to fifteen seconds for
-- it to: its @z3.alive@ stays the same for two seconds. One that is ended
-- between emptying the file and writing it leaves it empty, and it stays so.
solverEnds :: Server -> IO Bool
solverEnds server = go (15 :: Int) (0 :: Int) =<< count
 where
  count = do
    r <- try (readFile (server.root </> "z3.alive") >>= \s -> evaluate (length s) >> pure s)
    pure (either (const Nothing) Just (r :: Either IOException String))
  go _ 2 _ = pure True
  go 0 _ _ = pure False
  go n still earlier = do
    threadDelay 1_000_000
    now <- count
    go (n - 1) (if now == earlier && now /= Nothing then still + 1 else 0) now

request :: Server -> Int -> Text -> [(Aeson.Key, Value)] -> IO ()
request server = requestOn server "rules"

requestOn :: Server -> String -> Int -> Text -> [(Aeson.Key, Value)] -> IO ()
requestOn server file n method params = send server $ object
  [ "jsonrpc" .= ("2.0" :: Text)
  , "id" .= n
  , "method" .= method
  , "params" .= object (("textDocument" .= object ["uri" .= docUri server file]) : params)
  ]

-- | Hover at a line and character, counted from 0.
hover :: Server -> Int -> Int -> Int -> IO ()
hover server n line character =
  request server n "textDocument/hover" ["position" .= object ["line" .= line, "character" .= character]]

-- | What a hover answer shows, if it shows anything.
hoverShows :: Value -> Maybe Text
hoverShows = parseMaybe (Aeson.withObject "answer" \o -> o .: "result" >>= (.: "contents") >>= (.: "value"))

-- | Whether the answering solver was given a script.
wasAsked :: Server -> IO Bool
wasAsked server = doesFileExist (server.root </> "z3.in")

axeyumWasAsked :: Server -> IO Bool
axeyumWasAsked server = doesFileExist (server.root </> "l4-axeyum.in")

-- | Ask for the verdict on the @#ASSERT@ that starts at a line and column,
-- counted from 1.
proveAssertion :: Server -> Int -> Int -> Int -> IO ()
proveAssertion server n line column =
  request server n "l4/proveAssertion" ["srcPos" .= object ["line" .= line, "column" .= column]]

-- | A @l4/proveAssertion@ answer's verdict, the line its range starts on, and
-- its text; 'Nothing' for a null result.
proofOf :: Value -> Maybe (Text, Int, Text)
proofOf = parseMaybe $ Aeson.withObject "answer" \o -> do
  r <- o .: "result"
  (,,) <$> r .: "verdict" <*> (r .: "range" >>= (.: "start") >>= (.: "line")) <*> r .: "text"

-- | Whether an answer is a null result.
isNull :: Value -> Bool
isNull = (== Just Null) . parseMaybe (Aeson.withObject "answer" (.: "result"))

-- | The answer to a request, with nothing else asked meanwhile.
answerTo :: Server -> Int -> IO Value
answerTo server n = nextAnswer server 30 >>= \case
  Just (m, a) | m == n -> pure a
  other -> fail ("expected the answer to " <> show n <> ", not " <> show other)

-- | Forget that the answering solver was asked.
forgetAsked :: Server -> IO ()
forgetAsked server = removeFile (server.root </> "z3.in")

cancel :: Server -> Int -> IO ()
cancel server n = notify server "$/cancelRequest" (object ["id" .= n])

-- | The next answer to one of this client's requests, if one comes within the
-- given seconds; what else the server says meanwhile is passed over.
nextAnswer :: Server -> Int -> IO (Maybe (Int, Value))
nextAnswer server secs = timeout (secs * 1_000_000) go
 where
  go = readChan server.inbox >>= maybe go pure . parseMaybe answer
  answer :: Value -> Parser (Int, Value)
  answer = Aeson.withObject "answer" \o -> do
    method <- o .:? "method" :: Parser (Maybe Text)
    when (method /= Nothing) (fail "a message from the server, not an answer")
    (,Object o) <$> o .: "id"

-- | An answer's error code, or 'Nothing' for a result.
errorCode :: Value -> Maybe Int
errorCode = parseMaybe (Aeson.withObject "answer" \o -> o .: "error" >>= (.: "code"))

errorText :: Value -> Maybe Text
errorText = parseMaybe (Aeson.withObject "answer" \o -> o .: "error" >>= (.: "message"))

-- | The id of the server's request for the client's @jl4@ settings, once it makes
-- one.
settingsRequest :: Server -> IO Value
settingsRequest server = readChan server.inbox >>= maybe (settingsRequest server) pure . parseMaybe asks
 where
  asks :: Value -> Parser Value
  asks = Aeson.withObject "request" \o -> do
    method <- o .: "method" :: Parser Text
    sections <- o .: "params" >>= (.: "items") >>= traverse (.: "section") :: Parser [Text]
    when (method /= "workspace/configuration" || sections /= ["jl4"]) (fail "another message")
    o .: "id"

-- | How many times slower than a quiet machine this one is now, from how long
-- a small @l4/prove@ of the same kind of file takes on a server with a real z3.
-- A time that is fixed for the example that reaches the evaluator's recursion
-- depth is a measure of the machine it was set on: on a loaded host the
-- evaluator's own time-out came first, and said so, with the same verdict.
-- The same is done for the service's examples in jl4-service-test
-- (legalese/l4-ide#873, @fastCaseSeconds@ in its IntegrationSpec), which this
-- suite cannot import; here the fast case is a prove of 'bigMonth' with the
-- month at which it fails brought down to a hundred, so that the evaluator
-- checks the solver's counterexample and the whole run is short.
-- The first prove is not counted, because it pays for what the first analysis
-- of a server does once; of the two after it the slower counts.
-- A prove that does not say what it says for this file (one proved, one
-- refuted) is no reading: it fails the example, by name, so that an unknown
-- from a solver that did not answer is not taken for a slow machine.
-- Never under 1, so a quiet machine keeps the limits it has, and never over
-- 'proveSlowdownCap'.
proveSlowdown :: Server -> IO Double
proveSlowdown server = do
  when (small 1 == bigMonth) $
    fail "calibrating by a small l4/prove: bigMonth no longer holds the month 999999 that the calibration brings down, so it would run the full month of a million"
  _ <- timedProve 1
  slowest <- maximum <$> traverse timedProve [2, 3]
  let slowdown = min proveSlowdownCap (max 1 (slowest / quietProveSeconds))
  -- so that a failure in the log says what the limits were and why
  hPutStrLn stderr $
    "a small l4/prove takes " <> show (fromIntegral (round (slowest * 100) :: Int) / 100 :: Double)
      <> " s here now, so this machine is " <> show (fromIntegral (round (slowdown * 100) :: Int) / 100 :: Double)
      <> " times slower than a quiet one"
  pure slowdown
 where
  -- the month differs from one call to the next, so that a server that came to
  -- keep what it proved could not make the second and third readings nothing
  -- (@l4/prove@ keeps nothing today; a hover does)
  small :: Int -> Text
  small n = Text.replace "999999" (Text.pack (show (100 - n))) bigMonth
  timedProve :: Int -> IO Double
  timedProve n = do
    let file = "calibration" <> show n
        asked = 100 + n
    start <- getMonotonicTime
    open server file 1 (small n)
    requestOn server file asked "l4/prove" ["solvers" .= ["z3" :: Text], "timeout" .= (30 :: Int)]
    answered <- nextAnswer server 300
    end <- getMonotonicTime
    case answered of
      Just (m, answer) | m == asked ->
        if maybe False ("1 proved, 1 refuted" `Text.isInfixOf`) (reportText answer)
          then pure (end - start)
          else fail ("calibrating by a small l4/prove: expected \"1 proved, 1 refuted\", got " <> show (reportText answer))
      other -> fail ("calibrating by a small l4/prove: expected its answer within 300 s, not " <> show other)

-- | The most 'proveSlowdown' may read for the machine to count as quiet: 0.3 s. On
-- nye on 2026-12-29, at a host load of 4 to 6, it read 0.20, 0.22 and 0.26 s in
-- three runs, and 0.40 s in a fourth (a one-minute load of 6, a fifteen-minute load of 25). At a
-- host load of 20 to 33 it read 0.36 s, with ten CPU hogs added to a load of about
-- 40 0.37 s, at a load of 83 to 97 0.44 s, and with thirty hogs added 0.81 s. 0.3
-- is a bound over the quiet readings with room for jitter, not a measured limit.
-- A machine that reads 0.3 s or less keeps the limits it has; one that reads more
-- gets larger ones.
quietProveSeconds :: Double
quietProveSeconds = 0.3

-- | The most 'proveSlowdown' will say: a request of 120 s becomes 720 s, and the
-- wait of 300 s for its answer 1800 s.
proveSlowdownCap :: Double
proveSlowdownCap = 6

-- | The text report of an analysis's result.
reportText :: Value -> Maybe Text
reportText = parseMaybe (Aeson.withObject "answer" \o -> o .: "result" >>= (.: "text"))

requestCancelled :: Int
requestCancelled = -32800

-- | The files the agreement examples run, as paths from this package's
-- directory: every file in @tests-cli/fixtures/verify@ (main's folder of
-- fixtures, of which l4-cli-test runs only @wide-alternatives.l4@), and every
-- @verify-*.l4@ file in @tests-cli/fixtures@ (the ones l4-cli-test's @l4 verify@
-- examples run, and the files they import). Not the other inputs of those
-- examples: a file with an error, the Reg CF source, and sources written to
-- temporary files. A file that another imports is among them too, which is
-- fine: the command and the request must agree on it as well.
verifyFixtures :: IO [FilePath]
verifyFixtures = do
  let fixtures = "tests-cli" </> "fixtures"
      folder = fixtures </> "verify"
  inFolder <- do
    there <- doesDirectoryExist folder
    if there then map (folder </>) . filter (".l4" `isSuffixOf`) <$> listDirectory folder else pure []
  beside <- map (fixtures </>) . filter (\f -> "verify-" `isPrefixOf` f && ".l4" `isSuffixOf` f) <$> listDirectory fixtures
  pure (sort (inFolder <> beside))

-- | Ask @l4/verify@ for a file that is open under its own path, so that what it
-- imports is found where the command finds it.
verifyAt :: Server -> Uri -> Int -> [(Aeson.Key, Value)] -> IO ()
verifyAt server uri n params = send server $ object
  [ "jsonrpc" .= ("2.0" :: Text)
  , "id" .= n
  , "method" .= ("l4/verify" :: Text)
  , "params" .= object (("textDocument" .= object ["uri" .= uri]) : params)
  ]

openAt :: Server -> Uri -> Text -> IO ()
openAt server uri text = notify server "textDocument/didOpen" $ object
  [ "textDocument" .= object
      [ "uri" .= uri
      , "languageId" .= ("l4" :: Text)
      , "version" .= (1 :: Int)
      , "text" .= text
      ]
  ]

-- | The request's report, put as the command puts it where the two differ by
-- design: the file is named by its URI and not by its path (so it is left out),
-- and an option by its parameter (@maxNodes=@) and not its flag
-- (@--max-nodes=@). Only the request's report is put so, and the command's is
-- read as it is, so that an option spelt the other way in either report fails
-- the comparison ('stringsOf' checks the request's own spelling).
asCommandSays :: Value -> Value
asCommandSays = \case
  Object o -> Object (KeyMap.map optionNames (KeyMap.delete "file" o))
  v -> v
 where
  optionNames = \case
    String t -> String (Text.replace "maxNodes=" "--max-nodes=" t)
    Object o -> Object (KeyMap.map optionNames o)
    Array a -> Array (fmap optionNames a)
    v -> v

-- | The command's report as it is, but for the file, which it names by its path.
withoutFile :: Value -> Value
withoutFile = \case
  Object o -> Object (KeyMap.delete "file" o)
  v -> v

-- | Every string value in a report.
stringsOf :: Value -> [Text]
stringsOf = \case
  String t -> [t]
  Object o -> concatMap stringsOf (KeyMap.elems o)
  Array a -> concatMap stringsOf a
  _ -> []

-- | The report of an analysis request's answer, if it gave one.
reportOf :: Value -> Maybe Value
reportOf = parseMaybe (Aeson.withObject "answer" \o -> o .: "result" >>= (.: "report"))

spec :: Spec
spec = describe "the analysis requests" do
  it "answers a cancelled l4/prove as cancelled, and stops its solver" do
    withStandInSolver [] \server -> do
      open server "rules" 1 rules
      request server 2 "l4/prove" ["solvers" .= ["z3" :: Text], "timeout" .= (200 :: Int)]
      solverStartsWithin server 30 `shouldReturn` True
      cancel server 2
      fmap (fmap errorCode) <$> nextAnswer server 5 `shouldReturn` Just (2, Just requestCancelled)
      solverEnds server `shouldReturn` True

  it "stops the solver at l4/prove's timeout, and answers then" do
    withStandInSolver [] \server -> do
      open server "rules" 1 rules
      request server 2 "l4/prove" ["solvers" .= ["z3" :: Text], "timeout" .= (2 :: Int)]
      solverStartsWithin server 30 `shouldReturn` True
      -- the stand-in would answer nothing for a minute
      answer <- nextAnswer server 15
      fmap fst answer `shouldBe` Just 2
      fmap (Text.isInfixOf "timeout after 2s") (reportText . snd =<< answer) `shouldBe` Just True
      solverEnds server `shouldReturn` True

  -- legalese/l4-ide#1275
  describe "stops the solver that a request waits for, when the server ends" do
    let endedBy what end = it ("by " <> what) do
          withStandInSolver [] \server -> do
            open server "rules" 1 rules
            request server 2 "l4/prove" ["solvers" .= ["z3" :: Text], "timeout" .= (200 :: Int)]
            solverStartsWithin server 30 `shouldReturn` True
            () <- end server
            endsWithin (20 :: Int) server.program `shouldReturn` True
            solverEnds server `shouldReturn` True
        -- not 'waitForProcess' under 'timeout': linked without @-threaded@, the
        -- time limit would have to wait for it too. This suite is linked with
        -- it, but asking every 50 ms serves either way.
        endsWithin secs program = go (secs * 20)
         where
          go n = getProcessExitCode program >>= \case
            Just _ -> pure True
            Nothing | n > 0 -> threadDelay 50_000 >> go (n - 1)
            Nothing -> pure False
        bySignal name sig = when (Info.os /= "mingw32") do
          endedBy name \server -> getPid server.program >>= \case
            Just pid -> callProcess "kill" ["-" <> sig, show pid]
            Nothing -> expectationFailure "the server ended before it was sent a signal"
    endedBy "shutdown and exit, as an editor that quits asks" \server -> do
      send server $ object ["jsonrpc" .= ("2.0" :: Text), "id" .= (3 :: Int), "method" .= ("shutdown" :: Text)]
      send server $ object ["jsonrpc" .= ("2.0" :: Text), "method" .= ("exit" :: Text)]
    endedBy "the end of its input, as when the editor is gone" \server -> hClose server.input
    bySignal "SIGTERM" "TERM"
    around_ withHangupHeard $ bySignal "SIGHUP" "HUP"
    bySignal "SIGINT" "INT"

  -- legalese/l4-ide#1290: the server goes on, for other pages, so its end does
  -- not end the solver, and nobody is left to cancel the request.
  it "stops the solver that a request waits for, when the web page that asked is closed" do
    let inPage server = do
          open server "rules" 1 rules
          request server 2 "l4/prove" ["solvers" .= ["z3" :: Text], "timeout" .= (200 :: Int)]
          solverStartsWithin server 30 `shouldReturn` True
    withPageUsing (stubSolver "Hangs" []) inPage \server -> do
      solverEnds server `shouldReturn` True
      getProcessExitCode server.program `shouldReturn` Nothing

  -- For SIGKILL, which the server cannot catch: the solver's own limit, two
  -- seconds past the server's.
  it "gives the solver a limit of its own" do
    withStandInSolver [] \server -> do
      open server "rules" 1 rules
      request server 2 "l4/prove" ["solvers" .= ["z3" :: Text], "timeout" .= (200 :: Int)]
      solverStartsWithin server 30 `shouldReturn` True
      args <- readFile (server.root </> "z3.args")
      words args `shouldContain` ["-T:202"]

  it "runs no more at once than --max-analyses; the next waits its turn, and can be cancelled while it waits" do
    withStandInSolver ["--max-analyses", "1"] \server -> do
      open server "rules" 1 rules
      request server 2 "l4/prove" ["solvers" .= ["z3" :: Text], "timeout" .= (200 :: Int)]
      solverStartsWithin server 30 `shouldReturn` True
      -- the one slot is the prover's, so this waits
      request server 3 "l4/verify" []
      nextAnswer server 2 `shouldReturn` Nothing
      cancel server 3
      fmap (fmap errorCode) <$> nextAnswer server 30 `shouldReturn` Just (3, Just requestCancelled)
      -- and this one runs once the prover gives its slot back
      request server 4 "l4/verify" []
      cancel server 2
      first <- nextAnswer server 30
      second <- nextAnswer server 30
      let byId = [(n, errorCode a) | Just (n, a) <- [first, second]]
      lookup 2 byId `shouldBe` Just (Just requestCancelled)
      lookup 4 byId `shouldBe` Just Nothing
      solverEnds server `shouldReturn` True

  -- l4/verify's report must be worked out before the request returns, not
  -- while the answer is sent, where it held up every message.
  it "works out a long l4/verify on the request's own thread: other requests are answered meanwhile, and a cancel stops it" do
    withStandInSolver [] \server -> do
      open server "slow" 1 slowRules
      open server "rules" 1 rules
      requestOn server "slow" 2 "l4/verify" []
      threadDelay 500_000
      requestOn server "rules" 3 "textDocument/hover" ["position" .= object ["line" .= (0 :: Int), "character" .= (8 :: Int)]]
      fmap (fmap errorCode) <$> nextAnswer server 3 `shouldReturn` Just (3, Nothing)
      cancel server 2
      fmap (fmap errorCode) <$> nextAnswer server 3 `shouldReturn` Just (2, Just requestCancelled)

  it "holds its slot while it works out a long l4/verify" do
    withStandInSolver ["--max-analyses", "1"] \server -> do
      open server "slow" 1 slowRules
      open server "rules" 1 rules
      requestOn server "slow" 2 "l4/verify" []
      threadDelay 500_000
      -- the one slot is verify's, so the prover waits and starts no solver
      request server 3 "l4/prove" ["solvers" .= ["z3" :: Text], "timeout" .= (200 :: Int)]
      solverStartsWithin server 2 `shouldReturn` False
      cancel server 2
      fmap (fmap errorCode) <$> nextAnswer server 3 `shouldReturn` Just (2, Just requestCancelled)
      solverStartsWithin server 30 `shouldReturn` True
      cancel server 3
      fmap (fmap errorCode) <$> nextAnswer server 5 `shouldReturn` Just (3, Just requestCancelled)
      solverEnds server `shouldReturn` True

  -- The verdicts are L4.Prove.Engine's, as the command's are; these run them end
  -- to end with a real solver.
  describe "with a real z3" do
    it "proves one #ASSERT and refutes another over an ASSUME" do
      withRealSolver \server -> do
        open server "rules" 1 assumeVerdicts
        request server 2 "l4/prove" ["solvers" .= ["z3" :: Text], "timeout" .= (30 :: Int)]
        answer <- nextAnswer server 90
        fmap fst answer `shouldBe` Just 2
        (reportText . snd =<< answer) `shouldSatisfy` maybe False ("1 proved, 1 refuted" `Text.isInfixOf`)

    it "proves one #ASSERT and refutes another over a section GIVEN" do
      withRealSolver \server -> do
        open server "rules" 1 givenVerdicts
        request server 2 "l4/prove" ["solvers" .= ["z3" :: Text], "timeout" .= (30 :: Int)]
        answer <- nextAnswer server 90
        fmap fst answer `shouldBe` Just 2
        (reportText . snd =<< answer) `shouldSatisfy` maybe False ("1 proved, 1 refuted" `Text.isInfixOf`)

    it "proves and refutes an #ASSERT over a date built from an input, as l4 prove does" do
      withRealSolver \server -> do
        open server "rules" 1 dateVerdicts
        request server 2 "l4/prove" ["solvers" .= ["z3" :: Text], "timeout" .= (30 :: Int)]
        answer <- nextAnswer server 90
        fmap fst answer `shouldBe` Just 2
        let report = reportText . snd =<< answer
        report `shouldSatisfy` maybe False ("1 proved, 1 refuted" `Text.isInfixOf`)
        report `shouldSatisfy` maybe False (not . ("out of fragment" `Text.isInfixOf`))

    it "decides an #ASSERT over a rule that can REFUSE, and one over a MAYBE, as l4 prove does" do
      withRealSolver \server -> do
        open server "rules" 1 refuseAndMaybe
        request server 2 "l4/prove" ["solvers" .= ["z3" :: Text], "timeout" .= (30 :: Int)]
        answer <- nextAnswer server 90
        fmap fst answer `shouldBe` Just 2
        let report = reportText . snd =<< answer
        report `shouldSatisfy` maybe False ("2 proved, 1 unknown" `Text.isInfixOf`)
        report `shouldSatisfy` maybe False ("the assertion is refused, not decided, at n = " `Text.isInfixOf`)
        report `shouldSatisfy` maybe False (not . ("a bug in l4 prove" `Text.isInfixOf`))

    it "says that an #ASSERT whose premises never hold is vacuous" do
      withRealSolver \server -> do
        open server "rules" 1 vacuousAssert
        request server 2 "l4/prove" ["solvers" .= ["z3" :: Text], "timeout" .= (30 :: Int)]
        report <- reportText <$> answerTo server 2
        report `shouldSatisfy` maybe False ("1 vacuous" `Text.isInfixOf`)
        hover server 4 2 10
        vacuous <- answerTo server 4
        hoverShows vacuous `shouldSatisfy` maybe False ("```text\n\x26A0\xFE0F assertion is proved, but only because its premises never hold" `Text.isPrefixOf`)
        proveAssertion server 5 3 1
        (fmap (\(v, l, _) -> (v, l)) . proofOf <$> answerTo server 5) `shouldReturn` Just ("vacuous", 3)

    it "writes a name of several words in backticks, in the report, its JSON and a hover" do
      withRealSolver \server -> do
        open server "rules" 1 givenVerdicts
        request server 2 "l4/prove" ["solvers" .= ["z3" :: Text], "timeout" .= (30 :: Int)]
        answer <- answerTo server 2
        reportText answer `shouldSatisfy` maybe False ("counterexample: `the amount` = " `Text.isInfixOf`)
        Text.pack (show answer) `shouldSatisfy` ("\"`the amount`\"" `Text.isInfixOf`)
        hover server 3 3 10
        shown <- answerTo server 3
        hoverShows shown `shouldSatisfy` maybe False ("Counterexample: `the amount` = " `Text.isInfixOf`)

    -- What is kept between edits is the solver's answer; the evaluator checks it in
    -- the file as it is. (The two files have one script: found in review.)
    it "does not give an old verdict again where an edit changed what the evaluator says" do
      withRealSolver \server -> do
        open server "rules" 1 missedCase
        proveAssertion server 2 11 1
        first <- answerTo server 2
        proofOf first `shouldSatisfy` maybe False (\(v, _, t) -> v == "refuted" && "Add a WHEN branch" `Text.isInfixOf` t)
        change server "rules" 2 refusedCase
        _ <- awaitChecked server "rules" (ofVersion 2)
        proveAssertion server 3 12 1
        second <- answerTo server 3
        proofOf second `shouldSatisfy` maybe False (\(v, _, t) -> v == "unknown" && "no fee is set for blue" `Text.isInfixOf` t)

    it "proves and refutes an #ASSERT over a type that takes parameters" do
      withRealSolver \server -> do
        open server "rules" 1 parametricVerdicts
        request server 2 "l4/prove" ["solvers" .= ["z3" :: Text], "timeout" .= (30 :: Int)]
        answer <- nextAnswer server 90
        fmap fst answer `shouldBe` Just 2
        let report = reportText . snd =<< answer
        report `shouldSatisfy` maybe False ("1 proved, 1 refuted" `Text.isInfixOf`)
        report `shouldSatisfy` maybe False (not . ("out of fragment" `Text.isInfixOf`))

    it "does not count the evaluator's stop at a month of a million against a claim about Date, as l4 prove does not" do
      withRealSolver \server -> do
        -- 120 s for the request and 300 s for its answer on a quiet machine, and
        -- more in step with how slow this one is now ('proveSlowdown')
        slowdown <- proveSlowdown server
        let seconds n = ceiling (slowdown * fromIntegral (n :: Int)) :: Int
        open server "rules" 1 bigMonth
        request server 2 "l4/prove" ["solvers" .= ["z3" :: Text], "timeout" .= seconds 120]
        answer <- nextAnswer server (seconds 300)
        fmap fst answer `shouldBe` Just 2
        let report = reportText . snd =<< answer
        report `shouldSatisfy` maybe False ("1 proved, 1 unknown" `Text.isInfixOf`)
        -- the editor's report says DEFECT where l4 prove says ENCODING DEFECT
        report `shouldSatisfy` maybe False (not . ("DEFECT" `Text.isInfixOf`))
        -- the stop is the recursion depth: on truenas, 2026-12-19, the whole
        -- example took 19 s; the request allows 120 s, and more where the
        -- machine is slower, so that the depth is reached before the editor's
        -- own time-out: that stop leaves the verdict as it is and gives another
        -- reason (legalese/l4-ide#1556)
        report `shouldSatisfy` maybe False ("the evaluator stopped at a limit there before it could say: Stack overflow" `Text.isInfixOf`)

  describe "l4/obligations" do
    let textOf server n file = do
          requestOn server file n "l4/obligations" []
          fromMaybe "" . reportText <$> answerTo server n
    it "lists the #TRACEs of the file it is asked about, over a contract that another file defines" do
      withClientUsing (\dir -> writeSale dir >> pure ([], [])) (object []) \server -> do
        open server "task" 1 (Text.unlines ["IMPORT sale", "", "#TRACE `the sale` 1000 AT 0 WITH"])
        t <- textOf server 2 "task"
        t `shouldSatisfy` ("Buyer does pay OF 1000 now (at 0) \x2192 fulfilled" `Text.isInfixOf`)
        t `shouldSatisfy` ("Next deadline: 7 (Buyer: pay OF 1000)" `Text.isInfixOf`)
    it "has nothing to do for a file with contracts and no #TRACE, and does not list them" do
      withClientUsing (const (pure ([], []))) (object []) \server -> do
        open server "sale" 1 sale
        t <- textOf server 2 "sale"
        t `shouldSatisfy` ("Nothing to list: the file has no #TRACE directive." `Text.isPrefixOf`)
        t `shouldNotSatisfy` ("Buyer" `Text.isInfixOf`)
    it "makes no outbound call" do
      withClientUsing (const (pure ([], []))) (object []) \server -> do
        open server "calls" 1 (Text.unlines
          [ "DECLARE Person IS ONE OF Buyer, Seller"
          , "DECLARE Action IS ONE OF"
          , "  send HAS letter IS A STRING"
          , ""
          , "GIVETH A DEONTIC Person Action"
          , "`the notice` MEANS"
          , "  PARTY Buyer"
          , "  MUST send (FETCH \"https://example.invalid/\")"
          , "  WITHIN 7"
          , ""
          , "#TRACE `the notice` AT 0 WITH"
          ])
        t <- textOf server 2 "calls"
        t `shouldSatisfy` ("This needs a request (FETCH), and no request is made here." `Text.isInfixOf`)
    it "refuses a file that reads the norm log, as l4 lts does" do
      withClientUsing (const (pure ([], []))) (object []) \server -> do
        open server "log" 1 (Text.unlines
          [ "DECLARE Person IS ONE OF Buyer"
          , "DECLARE Action IS ONE OF pay"
          , ""
          , "GIVETH A DEONTIC Person Action"
          , "`the sale` MEANS"
          , "  PARTY Buyer"
          , "  MUST pay"
          , "  WITHIN 7"
          , "  LEST (PARTY Buyer MAY pay PROVIDED OUTSTANDING (PARTY Buyer MUST pay))"
          , ""
          , "#TRACE `the sale` AT 0 WITH"
          ])
        requestOn server "log" 2 "l4/obligations" []
        answer <- answerTo server 2
        errorText answer `shouldSatisfy` maybe False ("reads the norm log" `Text.isInfixOf`)

    it "does not date a deadline that names an imported rule which reads the clock" do
      let lib = "`the period` MEANS ((DATE_SERIAL TODAY) MODULO 7) PLUS 3\n"
      withClientUsing (\dir -> Text.writeFile (dir </> "quayside.l4") lib >> pure ([], [])) (object []) \server -> do
        open server "task" 1 (Text.unlines
          [ "IMPORT quayside"
          , ""
          , "TIMEZONE IS \"Asia/Singapore\""
          , ""
          , "DECLARE Person IS ONE OF Buyer"
          , "DECLARE Action IS ONE OF pay"
          , ""
          , "GIVETH A DEONTIC Person Action"
          , "`the sale` MEANS PARTY Buyer MUST pay WITHIN `the period`"
          , ""
          , "#TRACE `the sale` AT 0 WITH"
          ])
        t <- textOf server 2 "task"
        t `shouldSatisfy` ("its deadline is not known here" `Text.isInfixOf`)
    it "refuses a file whose import reads the norm log" do
      let lib = Text.unlines
            [ "DECLARE Person IS ONE OF Buyer"
            , "DECLARE Action IS ONE OF pay"
            , ""
            , "GIVETH A DEONTIC Person Action"
            , "`the sale` MEANS"
            , "  PARTY Buyer"
            , "  MUST pay"
            , "  WITHIN 7"
            , "  LEST (PARTY Buyer MAY pay PROVIDED OUTSTANDING (PARTY Buyer MUST pay))"
            ]
      withClientUsing (\dir -> Text.writeFile (dir </> "logged.l4") lib >> pure ([], [])) (object []) \server -> do
        open server "task" 1 (Text.unlines ["IMPORT logged", "", "#TRACE `the sale` AT 0 WITH"])
        requestOn server "task" 2 "l4/obligations" []
        answer <- answerTo server 2
        errorText answer `shouldSatisfy` maybe False ("reads the norm log" `Text.isInfixOf`)

  describe "a hover" do
    it "shows l4 prove's verdict on an #ASSERT that reads an ASSUME" do
      withAnsweringSolver \server -> do
        open server "rules" 1 hoverRules
        hover server 2 2 10
        answer <- nextAnswer server 30
        (hoverShows . snd =<< answer) `shouldSatisfy` maybe False ("```text\n\x2705 assertion is proved\n\nNo value" `Text.isPrefixOf`)
        wasAsked server `shouldReturn` True

    -- a text is only a place in an order to the solver, so its script is the
    -- same for another text
    it "asks again when only a text in the #ASSERT has changed" do
      withAnsweringSolver \server -> do
        let about state = "ASSUME `the state` IS A STRING\n\n#ASSERT (NOT `the state` EQUALS \"" <> state <> "\") OR `the state` EQUALS \"" <> state <> "\"\n"
        open server "rules" 1 (about "Texas")
        hover server 2 2 10
        _ <- nextAnswer server 30
        wasAsked server `shouldReturn` True
        removeFile (server.root </> "z3.in")
        change server "rules" 2 (about "Ohio")
        hover server 3 2 10
        _ <- nextAnswer server 30
        wasAsked server `shouldReturn` True

    it "asks no solver about anything but such an #ASSERT, and adds nothing there" do
      withAnsweringSolver \server -> do
        open server "rules" 1 hoverRules
        -- the ASSUME, and the #ASSERT the evaluator decides
        hover server 2 0 10
        hover server 3 4 10
        answers <- traverse (const (nextAnswer server 30)) [2, 3 :: Int]
        length [ () | Just _ <- answers ] `shouldBe` 2
        [ t | Just (_, a) <- answers, Just t <- [hoverShows a], "assertion is" `Text.isInfixOf` t ] `shouldBe` []
        wasAsked server `shouldReturn` False

    -- a solver that never answers has one of the two seconds; then values are
    -- tried, and the solver is asked in parts in what is left
    it "is answered in its two seconds where the solver never answers, and says what there was no time for" do
      withStandInSolver [] \server -> do
        open server "rules" 1 hoverRules
        _ <- awaitChecked server "rules" (ofVersion 1)
        started <- getMonotonicTime
        hover server 2 2 10
        shown <- hoverShows <$> answerTo server 2
        took <- subtract started <$> getMonotonicTime
        took `shouldSatisfy` (< 8) -- (two, with room for a machine that is busy)
        shown `shouldSatisfy` maybe False ("```text\n\x2754 assertion is undecided\n\nTimeout after 1s" `Text.isPrefixOf`)
        shown `shouldSatisfy` maybe False ("There were 2 seconds for all of this" `Text.isInfixOf`)
        shown `shouldSatisfy` maybe False ("`l4 prove` gives each step 10." `Text.isInfixOf`)
        solverEnds server `shouldReturn` True

    -- a proof stands without it, and says what it does not know
    it "says that there was no time to find whether any input meets the premises" do
      withStubSolver "ByPosition [(\"whether the premises\",Hangs)] (Says \"unsat\" 0)" [] \server -> do
        open server "rules" 1 vacuousAssert
        hover server 2 2 10
        shown <- hoverShows <$> answerTo server 2
        shown `shouldSatisfy` maybe False ("```text\n\x2705 assertion is proved" `Text.isPrefixOf`)
        shown `shouldSatisfy` maybe False ("not enough of them for finding whether any input meets its premises" `Text.isInfixOf`)

    it "is answered as cancelled when the pointer moves away, and stops its solver" do
      withStandInSolver [] \server -> do
        open server "rules" 1 hoverRules
        hover server 2 2 10
        solverStartsWithin server 30 `shouldReturn` True
        cancel server 2
        fmap (fmap errorCode) <$> nextAnswer server 5 `shouldReturn` Just (2, Just requestCancelled)
        solverEnds server `shouldReturn` True

  -- what is asked where the setting is the default is every other example's
  describe "with Axeyum as the solver in the reader's settings" do
    let experimental = "The setting `jl4.prove.solver` asks for Axeyum, which is an experimental solver."
        proves = "Says \"unsat\\n; note: no certificate\" 0"
        hovered server n = do
          hover server n 2 10
          fromMaybe "" . hoverShows <$> answerTo server n

    it "has a hover ask Axeyum and not z3, and z3 again once it is set back" do
      withStubAxeyum (Just proves) \server -> do
        open server "rules" 1 hoverRules
        setSolver server "axeyum"
        shown <- hovered server 2
        shown `shouldSatisfy` ("```text\n\x2705 assertion is proved\n\nNo value" `Text.isPrefixOf`)
        shown `shouldSatisfy` (experimental `Text.isInfixOf`)
        axeyumWasAsked server `shouldReturn` True
        wasAsked server `shouldReturn` False
        setSolver server "default"
        again <- hovered server 3
        again `shouldSatisfy` ("```text\n\x2705 assertion is proved\n\nNo value" `Text.isPrefixOf`)
        again `shouldSatisfy` (not . ("Axeyum" `Text.isInfixOf`))
        wasAsked server `shouldReturn` True

    it "reads the setting where the client is asked for it, as VS Code is" do
      withStubAxeyumFor (object ["workspace" .= object ["configuration" .= True]]) (Just proves) \server -> do
        wanted <- timeout 30_000_000 (settingsRequest server)
        case wanted of
          Nothing -> expectationFailure "the server did not ask for the settings"
          Just n -> send server (object ["jsonrpc" .= ("2.0" :: Text), "id" .= n, "result" .= [solverSetting "axeyum"]])
        open server "rules" 1 hoverRules
        shown <- hovered server 2
        shown `shouldSatisfy` (experimental `Text.isInfixOf`)
        wasAsked server `shouldReturn` False

    it "shows no proof where Axeyum is not found, says so, and asks no other solver" do
      withStubAxeyum Nothing \server -> do
        open server "rules" 1 hoverRules
        setSolver server "axeyum"
        shown <- hovered server 2
        shown `shouldSatisfy` ("```text\n\x2754 assertion is undecided\n\nNo solver was asked: the solver axeyum was asked for, but no axeyum was found: set AXEYUM_EXE or put l4-axeyum on PATH" `Text.isPrefixOf`)
        shown `shouldSatisfy` (experimental `Text.isInfixOf`)
        wasAsked server `shouldReturn` False
        request server 3 "l4/prove" []
        failed <- answerTo server 3
        reportText failed `shouldBe` Nothing
        errorText failed `shouldSatisfy` maybe False ("no axeyum was found" `Text.isInfixOf`)

    it "shows no proof where Axeyum gives no answer, says why, and asks no other solver" do
      withStubAxeyum (Just "SaysBoth \"unknown\" \"too hard: a reason\" 0") \server -> do
        open server "rules" 1 hoverRules
        setSolver server "axeyum"
        shown <- hovered server 2
        shown `shouldSatisfy` ("```text\n\x2754 assertion is undecided\n\nThe solver said unknown: too hard: a reason" `Text.isPrefixOf`)
        axeyumWasAsked server `shouldReturn` True
        wasAsked server `shouldReturn` False

    it "has the Inspector and l4/prove ask Axeyum too, unless a request names a solver itself" do
      withStubAxeyum (Just proves) \server -> do
        open server "rules" 1 hoverRules
        setSolver server "axeyum"
        proveAssertion server 2 3 1
        tracked <- proofOf <$> answerTo server 2
        tracked `shouldSatisfy` \case
          Just ("proved", 3, t) -> experimental `Text.isInfixOf` t
          _ -> False
        request server 3 "l4/prove" []
        report <- reportText <$> answerTo server 3
        report `shouldSatisfy` maybe False ("solver: stub-l4-axeyum version 0, an experimental solver" `Text.isInfixOf`)
        wasAsked server `shouldReturn` False
        request server 4 "l4/prove" ["solvers" .= ["z3" :: Text]]
        named <- reportText <$> answerTo server 4
        named `shouldSatisfy` maybe False ("solver: stub-z3 version 0" `Text.isInfixOf`)

    it "reports the open files again when the setting changes, so that the Inspector asks again" do
      withStubAxeyum (Just proves) \server -> do
        open server "rules" 1 hoverRules
        _ <- awaitChecked server "rules" (ofVersion 1)
        setSolver server "axeyum"
        _ <- awaitChecked server "rules" (ofVersion 1)
        proveAssertion server 2 3 1
        tracked <- proofOf <$> answerTo server 2
        tracked `shouldSatisfy` maybe False (\(_, _, t) -> experimental `Text.isInfixOf` t)

    it "keeps the setting where the client says only that something has changed" do
      withStubAxeyum (Just proves) \server -> do
        open server "rules" 1 hoverRules
        setSolver server "axeyum"
        notify server "workspace/didChangeConfiguration" (object ["settings" .= Null])
        shown <- hovered server 2
        shown `shouldSatisfy` (experimental `Text.isInfixOf`)
        wasAsked server `shouldReturn` False

    it "asks Axeyum again each time, since its user may have built it anew" do
      withStubAxeyum (Just proves) \server -> do
        open server "rules" 1 hoverRules
        setSolver server "axeyum"
        shown <- hovered server 2
        shown `shouldSatisfy` ("\x2705 assertion is proved" `Text.isInfixOf`)
        writeFile (server.root </> "l4-axeyum.reply") "SaysBoth \"unknown\" \"too hard\" 0"
        again <- hovered server 3
        again `shouldSatisfy` ("\x2754 assertion is undecided" `Text.isInfixOf`)

    it "gives Axeyum three seconds of a hover's six, and says where there are more" do
      withStubAxeyum (Just "Hangs") \server -> do
        open server "rules" 1 hoverRules
        setSolver server "axeyum"
        shown <- hovered server 2
        shown `shouldSatisfy` ("```text\n\x2754 assertion is undecided\n\nTimeout after 3s" `Text.isPrefixOf`)
        shown `shouldSatisfy` ("There were 6 seconds for all of this" `Text.isInfixOf`)
        shown `shouldSatisfy` ("`l4 prove --solver axeyum` gives each step 10." `Text.isInfixOf`)

    it "guesses at no solver where the setting is a word that it does not know" do
      withStubAxeyum (Just proves) \server -> do
        open server "rules" 1 hoverRules
        setSolver server "axeyun"
        shown <- hovered server 2
        shown `shouldSatisfy` ("```text\n\x2754 assertion is undecided\n\nNo solver was asked: the setting jl4.prove.solver is \"axeyun\"" `Text.isPrefixOf`)
        axeyumWasAsked server `shouldReturn` False
        wasAsked server `shouldReturn` False

  describe "l4/proveAssertion, for the Inspector" do
    it "answers null where no #ASSERT over an ASSUME starts, asking no solver" do
      withAnsweringSolver \server -> do
        open server "rules" 1 hoverRules
        -- the ASSUME, inside the #ASSERT but not where it starts, and the
        -- #ASSERT the evaluator decides
        proveAssertion server 2 1 1
        proveAssertion server 3 3 2
        proveAssertion server 4 5 1
        answers <- traverse (const (nextAnswer server 30)) [2, 3, 4 :: Int]
        [ n | Just (n, a) <- answers, isNull a ] `shouldMatchList` [2, 3, 4]
        wasAsked server `shouldReturn` False

    it "proves the #ASSERT that starts there, and proves it again only when an edit changes it" do
      withAnsweringSolver \server -> do
        open server "rules" 1 hoverRules
        proveAssertion server 2 3 1
        first <- answerTo server 2
        proofOf first `shouldSatisfy` \case
          Just ("proved", 3, t) -> "\x2705 assertion is proved\n\nNo value" `Text.isPrefixOf` t
          _ -> False
        wasAsked server `shouldReturn` True
        forgetAsked server
        -- a line above it moves it, but leaves it as it was
        change server "rules" 2 ("-- a note\n" <> hoverRules)
        _ <- awaitChecked server "rules" (ofVersion 2)
        proveAssertion server 3 4 1
        (fmap (\(v, l, _) -> (v, l)) . proofOf <$> answerTo server 3) `shouldReturn` Just ("proved", 4)
        wasAsked server `shouldReturn` False
        -- and an edit to it is proved anew
        change server "rules" 3 (Text.replace "PLUS 1 ABOVE `the amount`" "TIMES `the amount` AT LEAST 0" hoverRules)
        _ <- awaitChecked server "rules" (ofVersion 3)
        proveAssertion server 4 3 1
        (fmap (\(v, l, _) -> (v, l)) . proofOf <$> answerTo server 4) `shouldReturn` Just ("proved", 3)
        wasAsked server `shouldReturn` True

  -- The command and the request are one analysis, so neither can grow a check,
  -- a default or a field that the other lacks. Where they differ by design the
  -- difference is read past ('asCommandSays': the file's name, and an option's
  -- spelling in the request's report only), and nothing else is.
  describe "l4/verify reports what l4 verify reports with --format json" do
    fixtures <- runIO verifyFixtures
    it "has fixtures to compare" do
      fixtures `shouldSatisfy` (not . null)
    forM_ fixtures \fixture -> it fixture do
      l4 <- findExecutable "l4" >>= maybe (fail "l4 is not on the PATH: run this with cabal test") pure
      path <- makeAbsolute fixture
      (_, out, _) <- readProcessWithExitCode l4 ["verify", "--format", "json", path] ""
      source <- Text.readFile path
      withClientUsing (\_ -> pure ([], [])) (object []) \server -> do
        let uri = filePathToUri path
        openAt server uri source
        verifyAt server uri 2 []
        answer <- maybe (fail "no answer to l4/verify within 120 s") (pure . snd) =<< nextAnswer server 120
        case Aeson.decodeStrict (Text.encodeUtf8 (Text.pack out)) of
          Just cli -> do
            -- the request spells an option as a parameter, the command as a flag
            fmap stringsOf (reportOf answer) `shouldSatisfy` maybe False (not . any ("--max-nodes" `Text.isInfixOf`))
            stringsOf cli `shouldSatisfy` (not . any ("maxNodes=" `Text.isInfixOf`))
            fmap asCommandSays (reportOf answer) `shouldBe` Just (withoutFile cli)
          -- the command printed no report: it will not analyse the file, and
          -- the request refuses it as well
          Nothing -> errorCode answer `shouldSatisfy` (/= Nothing)

  -- A rule that may refuse is marked in the report, and fails the run only where
  -- the request asks it to, as the command does with --fail-on-may-refuse
  -- (decided by Claude 2026-12-26, pending Meng's review: the parameter's name).
  describe "l4/verify, for a rule that may refuse" do
    let reportAfter extra = do
          path <- makeAbsolute ("tests-cli" </> "fixtures" </> "verify-refuse.l4")
          source <- Text.readFile path
          withClientUsing (\_ -> pure ([], [])) (object []) \server -> do
            let uri = filePathToUri path
            openAt server uri source
            verifyAt server uri 2 extra
            maybe (fail "no answer to l4/verify within 120 s") (pure . snd) =<< nextAnswer server 120
        field name = parseMaybe (Aeson.withObject "answer" \o -> o .: "result" >>= (.: "report") >>= (.: name)) :: Value -> Maybe Value
    it "marks it, and leaves the report as passing" do
      answer <- reportAfter []
      field "ok" answer `shouldBe` Just (Bool True)
      (field "summary" answer >>= parseMaybe (Aeson.withObject "summary" (.: "mayRefuse"))) `shouldBe` Just (Number 1)
      reportText answer `shouldSatisfy` maybe False ("MAY REFUSE; no propositional findings where it answers" `Text.isInfixOf`)
    it "fails it, with failOnMayRefuse" do
      answer <- reportAfter ["failOnMayRefuse" .= True]
      field "ok" answer `shouldBe` Just (Bool False)
      field "failOnMayRefuse" answer `shouldBe` Just (Bool True)
      reportText answer `shouldSatisfy` maybe False ("failOnMayRefuse: true is set, so the run fails." `Text.isInfixOf`)
