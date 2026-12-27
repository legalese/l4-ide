-- | The analysis requests (@l4/verify@, @l4/coverage@, @l4/prove@,
-- @l4/obligations@) as a client
-- meets them: a cancelled one stops, solver and all; a solver is stopped at
-- the request's timeout; no more run at once than @--max-analyses@ allows,
-- the rest waiting their turn; and a long analysis holds up no other request.
-- The solver is @l4-solver-stub@, l4-cli-test's stand-in, told never to
-- answer, so that an analysis runs for as long as an example needs; it is a
-- program, not a shell script, so these examples run on Windows too.
-- That the reports agree with the @l4@ commands' is l4-agreement-test's.
-- A hover on an @#ASSERT@ over an ASSUME is proved the same way, and stops the
-- same way, and so is the Inspector's @l4/proveAssertion@, which gives a
-- verdict again without a solver when an edit leaves the assertion as it was.
module AnalysisRequestsSpec (spec) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Chan (readChan)
import Control.Exception (IOException, evaluate, try)
import Control.Monad (when)
import Data.Aeson (Value (..), object, (.:), (.:?), (.=))
import qualified Data.Aeson as Aeson
import Data.Aeson.Types (Parser, parseMaybe)
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.IO as Text
import System.Directory (copyFile, createDirectoryIfMissing, doesFileExist, exeExtension, findExecutable, removeFile)
import System.FilePath ((<.>), (</>))
import System.Timeout (timeout)

import FileCheckedSpec (Server (..), awaitChecked, change, docUri, notify, ofVersion, open, send, withClientUsing)

import Test.Hspec

-- | One assertion for @l4/prove@ to give the solver.
rules :: Text
rules = "ASSUME `the amount` IS A NUMBER\n\n#ASSERT `the amount` EQUALS FLOOR `the amount`\n"

-- | For a hover: an assertion over an ASSUME that holds (line 2, from 0), and
-- one the evaluator decides (line 4).
hoverRules :: Text
hoverRules = "ASSUME `the amount` IS A NUMBER\n\n#ASSERT `the amount` PLUS 1 ABOVE `the amount`\n\n#ASSERT 1 PLUS 1 EQUALS 2\n"

-- | Decisions that keep @l4/verify@ busy for seconds: each an OR of eight
-- pairs of conditions, about half a second each on a laptop.
slowRules :: Text
slowRules = Text.unlines (concatMap decision [1 .. 20 :: Int])
 where
  decision n =
    [ "GIVEN " <> Text.intercalate "\n      " [ "c" <> tshow i <> " IS A BOOLEAN" | i <- [1 .. 16 :: Int] ]
    , "GIVETH A BOOLEAN"
    , "DECIDE `rule " <> tshow n <> "` IF"
    , "       " <> Text.intercalate "\n    OR " [ "(c" <> tshow (2 * k + 1) <> " AND c" <> tshow (2 * k + 2) <> ")" | k <- [0 .. 7 :: Int] ]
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
-- (l4-cli-test's @StubReply@, written as 'show' writes it).
withStubSolver :: String -> [String] -> (Server -> IO a) -> IO a
withStubSolver reply args = withClientUsing prepare (object [])
 where
  prepare dir = do
    stub <- solverStub
    let bin = dir </> "bin"
        exe = bin </> "z3" <.> exeExtension
    createDirectoryIfMissing True bin
    copyFile stub exe
    writeFile (dir </> "z3.reply") reply
    pure (args, [("Z3_EXE", exe)])

solverStub :: IO FilePath
solverStub = findExecutable "l4-solver-stub" >>= maybe (fail "l4-solver-stub is not on the PATH: run this with cabal test") pure

-- | Whether the stand-in solver has started on a script, and is waiting,
-- within the seconds: its @z3.alive@ is there.
solverStartsWithin :: Server -> Int -> IO Bool
solverStartsWithin server secs = go (secs * 10)
 where
  go n = do
    started <- doesFileExist (server.root </> "z3.alive")
    if started || n <= 0 then pure started else threadDelay 100_000 >> go (n - 1)

-- | Whether the stand-in solver has stopped, waiting up to ten seconds for it
-- to: its @z3.alive@ count stays the same for a second.
solverEnds :: Server -> IO Bool
solverEnds server = go (10 :: Int) =<< count
 where
  count = do
    r <- try (readFile (server.root </> "z3.alive") >>= \s -> evaluate (length s) >> pure s)
    pure (either (const Nothing) Just (r :: Either IOException String))
  go 0 _ = pure False
  go n earlier = do
    threadDelay 1_000_000
    now <- count
    if now == earlier && now /= Nothing then pure True else go (n - 1) now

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

-- | The text report of an analysis's result.
reportText :: Value -> Maybe Text
reportText = parseMaybe (Aeson.withObject "answer" \o -> o .: "result" >>= (.: "text"))

requestCancelled :: Int
requestCancelled = -32800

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

  -- l4/verify's report is pure: it must be worked out before the request
  -- returns, not while the answer is sent, where it held up every message.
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

  -- A rule that may refuse is marked in the report, and fails the run only where
  -- the request asks it to, as the command does with --fail-on-may-refuse.
  describe "l4/verify, for a rule that may refuse" do
    let refusing = Text.unlines
          [ "GIVEN y IS A BOOLEAN"
          , "GIVETH A BOOLEAN"
          , "DECIDE `eligible` y IF y"
          , ""
          , "GIVEN y IS A BOOLEAN"
          , "GIVETH A BOOLEAN"
          , "DECIDE `combo` y IF `eligible` y AND REFUSE \"minors are not modelled\""
          ]
        verifyRefusing extra = withClientUsing (const (pure ([], []))) (object []) \server -> do
          open server "refusing" 1 refusing
          requestOn server "refusing" 2 "l4/verify" extra
          answerTo server 2
        reportField name = parseMaybe (Aeson.withObject "answer" \o -> o .: "result" >>= (.: "report") >>= (.: name)) :: Value -> Maybe Value
    it "marks it, and leaves the report as passing" do
      answer <- verifyRefusing []
      reportField "ok" answer `shouldBe` Just (Bool True)
      reportField "failOnMayRefuse" answer `shouldBe` Just (Bool False)
      (reportField "summary" answer >>= parseMaybe (Aeson.withObject "summary" (.: "mayRefuse"))) `shouldBe` Just (Number 1)
      reportText answer `shouldSatisfy` maybe False ("MAY REFUSE; no findings where it answers" `Text.isInfixOf`)
    it "fails it, with failOnMayRefuse" do
      answer <- verifyRefusing ["failOnMayRefuse" .= True]
      reportField "ok" answer `shouldBe` Just (Bool False)
      reportField "failOnMayRefuse" answer `shouldBe` Just (Bool True)
      reportText answer `shouldSatisfy` maybe False ("failOnMayRefuse: true is set, so the run fails." `Text.isInfixOf`)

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
        textOf server 2 "sale" `shouldReturn` "No #TRACE directives found in this file. Nothing to do."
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
        t `shouldSatisfy` ("safe mode" `Text.isInfixOf`)

  describe "a hover" do
    it "shows l4 prove's verdict on an #ASSERT that reads an ASSUME" do
      withAnsweringSolver \server -> do
        open server "rules" 1 hoverRules
        hover server 2 2 10
        answer <- nextAnswer server 30
        (hoverShows . snd =<< answer) `shouldSatisfy` maybe False ("```text\n\x2705 assertion is proved\n\nNo value" `Text.isPrefixOf`)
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

    it "is answered as cancelled when the pointer moves away, and stops its solver" do
      withStandInSolver [] \server -> do
        open server "rules" 1 hoverRules
        hover server 2 2 10
        solverStartsWithin server 30 `shouldReturn` True
        cancel server 2
        fmap (fmap errorCode) <$> nextAnswer server 5 `shouldReturn` Just (2, Just requestCancelled)
        solverEnds server `shouldReturn` True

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
        change server "rules" 3 (Text.replace "PLUS 1" "PLUS 2" hoverRules)
        _ <- awaitChecked server "rules" (ofVersion 3)
        proveAssertion server 4 3 1
        (fmap (\(v, l, _) -> (v, l)) . proofOf <$> answerTo server 4) `shouldReturn` Just ("proved", 3)
        wasAsked server `shouldReturn` True
