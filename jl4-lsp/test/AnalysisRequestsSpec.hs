-- | The analysis requests (@l4/verify@, @l4/coverage@, @l4/prove@) as a client
-- meets them: a cancelled one stops, solver and all, and no more run at once
-- than @--max-analyses@ allows, the rest waiting their turn. A stand-in solver
-- that never answers keeps an analysis running for as long as an example needs.
-- That the reports agree with the @l4@ commands' is l4-agreement-test's.
-- A hover on an @#ASSERT@ over an ASSUME is proved the same way, and stops the
-- same way, and so is the Inspector's @l4/proveAssertion@, which gives a
-- verdict again without a solver when an edit leaves the assertion as it was.
module AnalysisRequestsSpec (spec) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Chan (readChan)
import Control.Monad (when)
import Data.Aeson (Value (..), object, (.:), (.:?), (.=))
import qualified Data.Aeson as Aeson
import Data.Aeson.Types (Parser, parseMaybe)
import Data.Text (Text)
import qualified Data.Text as Text
import System.Directory (doesFileExist, getPermissions, removeFile, setOwnerExecutable, setPermissions)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.Info (os)
import System.Process (readProcessWithExitCode)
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

-- | A server whose z3 answers @--version@ and then never answers a script; it
-- writes its process id to @solver.pid@ in the server's directory first.
withStandInSolver :: [String] -> (Server -> IO a) -> IO a
withStandInSolver args = withSolverScript args \dir ->
  [ "echo $$ > " <> show (dir </> "solver.pid")
  , "exec sleep 300"
  ]

-- | A server whose z3 answers every script @unsat@, and leaves @asked@ in the
-- server's directory when it is given one.
withAnsweringSolver :: (Server -> IO a) -> IO a
withAnsweringSolver = withSolverScript [] \dir ->
  [ "cat > /dev/null"
  , "touch " <> show (dir </> "asked")
  , "echo unsat"
  ]

-- | A server whose z3 (@Z3_EXE@) is a shell script: it answers @--version@,
-- and runs these lines for a script.
withSolverScript :: [String] -> (FilePath -> [String]) -> (Server -> IO a) -> IO a
withSolverScript args body = withClientUsing prepare (object [])
 where
  prepare dir = do
    let exe = dir </> "z3"
    writeFile exe $ unlines $
      [ "#!/bin/sh"
      , "if [ \"$1\" = \"--version\" ]; then echo \"Z3 version 4.15.4 - 64 bit\"; exit 0; fi"
      ] <> body dir
    setPermissions exe . setOwnerExecutable True =<< getPermissions exe
    pure (args, [("Z3_EXE", exe)])

-- | The stand-in solver's process id, once an analysis has started it.
solverStarted :: Server -> IO String
solverStarted server = go (300 :: Int)
 where
  pidFile = server.root </> "solver.pid"
  go 0 = fail "the solver was never started"
  go n = do
    ready <- doesFileExist pidFile
    contents <- if ready then filter (/= '\n') <$> readFile pidFile else pure ""
    if null contents then threadDelay 100_000 >> go (n - 1) else pure contents

-- | Whether the process has ended, waiting up to ten seconds for it to.
ends :: String -> IO Bool
ends pid = go (100 :: Int)
 where
  go 0 = pure False
  go n = do
    (code, _, _) <- readProcessWithExitCode "kill" ["-0", pid] ""
    if code /= ExitSuccess then pure True else threadDelay 100_000 >> go (n - 1)

request :: Server -> Int -> Text -> [(Aeson.Key, Value)] -> IO ()
request server n method params = send server $ object
  [ "jsonrpc" .= ("2.0" :: Text)
  , "id" .= n
  , "method" .= method
  , "params" .= object (("textDocument" .= object ["uri" .= docUri server "rules"]) : params)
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
wasAsked server = doesFileExist (server.root </> "asked")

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
forgetAsked server = removeFile (server.root </> "asked")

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

requestCancelled :: Int
requestCancelled = -32800

spec :: Spec
spec = describe "the analysis requests" do
  it "answers a cancelled l4/prove as cancelled, and stops its solver" do
    when (os == "mingw32") (pendingWith "the stand-in solver is a shell script")
    withStandInSolver [] \server -> do
      open server "rules" 1 rules
      request server 2 "l4/prove" ["solvers" .= ["z3" :: Text], "timeout" .= (200 :: Int)]
      pid <- solverStarted server
      cancel server 2
      fmap (fmap errorCode) <$> nextAnswer server 30 `shouldReturn` Just (2, Just requestCancelled)
      ends pid `shouldReturn` True

  it "runs no more at once than --max-analyses; the next waits its turn, and can be cancelled while it waits" do
    when (os == "mingw32") (pendingWith "the stand-in solver is a shell script")
    withStandInSolver ["--max-analyses", "1"] \server -> do
      open server "rules" 1 rules
      request server 2 "l4/prove" ["solvers" .= ["z3" :: Text], "timeout" .= (200 :: Int)]
      _ <- solverStarted server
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

  describe "a hover" do
    it "shows l4 prove's verdict on an #ASSERT that reads an ASSUME" do
      when (os == "mingw32") (pendingWith "the stand-in solver is a shell script")
      withAnsweringSolver \server -> do
        open server "rules" 1 hoverRules
        hover server 2 2 10
        answer <- nextAnswer server 30
        (hoverShows . snd =<< answer) `shouldSatisfy` maybe False ("```text\n\x2705 assertion is proved\n\nNo value" `Text.isPrefixOf`)
        wasAsked server `shouldReturn` True

    it "asks no solver about anything but such an #ASSERT, and adds nothing there" do
      when (os == "mingw32") (pendingWith "the stand-in solver is a shell script")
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
      when (os == "mingw32") (pendingWith "the stand-in solver is a shell script")
      withStandInSolver [] \server -> do
        open server "rules" 1 hoverRules
        hover server 2 2 10
        pid <- solverStarted server
        cancel server 2
        fmap (fmap errorCode) <$> nextAnswer server 30 `shouldReturn` Just (2, Just requestCancelled)
        ends pid `shouldReturn` True

  describe "l4/proveAssertion, for the Inspector" do
    it "answers null where no #ASSERT over an ASSUME starts, asking no solver" do
      when (os == "mingw32") (pendingWith "the stand-in solver is a shell script")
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
      when (os == "mingw32") (pendingWith "the stand-in solver is a shell script")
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
