-- | The SMT solvers the analyses ask: found, started and read the same way by
-- the @l4@ commands and the language server.
--
-- A solver is a subprocess reading SMT-LIB2 text, never a library: z3
-- (@Z3_EXE@ if set, else the z3 shipped beside this program, else @z3@ on
-- @PATH@) and cvc5 (@CVC5_EXE@, else @cvc5@ on @PATH@). It is never looked
-- for in the current directory.
-- z3 is given a memory limit, 'z3MemoryMB' unless @Z3_MEMORY_MB@ sets another.
module LSP.L4.Analysis.Solver
  ( Solver (..)
  , runEitherWay
  , SolverKind (..)
  , kindName
  , kindEnv
  , readSolverKind
  , findZ3
  , lookForZ3
  , chunksOf
  , askingAtOnce
  , Chain (..)
  , Second (..)
  , resolveChain
  , twiceNamed
  ) where

import Base
import qualified Base.Text as Text
import Control.Concurrent (forkIOWithUnmask, threadDelay)
import Control.Concurrent.Async (waitEither, wait, withAsync)
import Control.Concurrent.MVar (MVar, modifyMVar, newEmptyMVar, newMVar, putMVar, readMVar)
import Control.Exception (IOException, SomeException, mask, onException, throwIO, try)
import Data.Char (isDigit)
import Data.Functor ((<&>))
import GHC.Conc (getNumProcessors)
import System.Directory (canonicalizePath, doesFileExist, findExecutablesInDirectories)
import System.Environment (getExecutablePath, lookupEnv)
import System.Exit (ExitCode (..))
import System.FilePath (getSearchPath, takeDirectory)
import System.Process (CreateProcess (..), StdStream (..), createProcess, proc, terminateProcess, waitForProcess)
import System.Timeout (timeout)

import LSP.L4.Analysis.Report (Surface (..), oneLine)

data Solver = Solver
  { solverName    :: Text
    -- ^ @z3@ or @cvc5@, as the report names it
  , solverVersion :: Text
  , solverRun     :: Int -> Text -> IO (Either Text Text)
    -- ^ seconds, script; 'Left' names a timeout or a crash
  }

-- | Ask one question written in two ways: the second way too, where the first
-- has no answer after a second. Which of the two is quicker is luck, and the
-- first answer stops the other.
runEitherWay :: Solver -> Int -> Text -> Text -> IO (Either Text Text)
runEitherWay solver secs one other =
  withAsync (solver.solverRun secs one) \a ->
    withAsync (threadDelay 1000000 *> solver.solverRun (secs - 1) other) \b ->
      waitEither a b >>= \case
        Left out | answers out || secs <= 1 -> pure out
                 | otherwise -> wait b <&> \out' -> if answers out' then out' else out
        Right out | answers out -> pure out
                  | otherwise -> wait a
 where
  answers = either (const False) (\out -> any (`Text.isPrefixOf` out) ["sat", "unsat"])

-- | The solvers the analyses can ask (smucclaw/l4-ide#1098).
data SolverKind = Z3 | Cvc5
  deriving stock (Eq, Show)

kindName :: SolverKind -> Text
kindName = \case
  Z3 -> "z3"
  Cvc5 -> "cvc5"

-- | The variable that names a solver's executable.
kindEnv :: SolverKind -> Text
kindEnv = \case
  Z3 -> "Z3_EXE"
  Cvc5 -> "CVC5_EXE"

-- | How each solver is told to read SMT-LIB2 on standard input. cvc5 1.4.2
-- reads it so, and answers as it does given the script as a file (measured
-- 2026-11-25 on every script of the l4 prove fixtures). @--dag-thresh=0@
-- makes cvc5 print each model value in full: by default it abbreviates a
-- part that occurs twice with @let@, which 'liftModelValue' does not read,
-- so a counterexample whose two fields hold equal records was unknown. On
-- the 26 scripts of the l4 prove fixtures, the flag changes that one model
-- and no other byte of output (measured 2026-11-25).
--
-- 'runBounded' keeps the time. z3 is told to stop by itself 'secondsToSpare'
-- later, for when this program is killed while it waits: nobody would stop z3
-- then, and it would work on.
kindArgs :: SolverKind -> Maybe Int -> Int -> [String]
kindArgs k limit secs = case k of
  Z3 -> ["-smt2", "-in"] <> [ "-memory:" <> show mb | Just mb <- [limit] ] <> ["-T:" <> show (secs + secondsToSpare)]
  Cvc5 -> ["--lang=smt2", "--dag-thresh=0"]

secondsToSpare :: Int
secondsToSpare = 5

-- | The memory z3 may use, in megabytes: a question large enough to need more
-- is unknown, "the solver ran out of memory". z3 stops itself at the limit,
-- prints @(error "out of memory")@ and exits with status 101 (measured on
-- z3 4.16.0: with `-memory:8` on a three-line script, and with `-memory:2048`
-- on the question that took z3 past 4 GB in under seven seconds, where it
-- stopped after 2.9 s at a footprint of 2,041 MB).
-- cvc5 is given no limit: no flag for one is known here.
z3MemoryMB :: Int
z3MemoryMB = 2048

-- | The variable that gives z3 another memory limit, in megabytes: for a
-- machine with less memory than 'z3MemoryMB' to spare.
z3MemoryEnv :: Text
z3MemoryEnv = "Z3_MEMORY_MB"

-- | The memory limit a solver is given, in megabytes: z3's is 'z3MemoryMB',
-- or what @Z3_MEMORY_MB@ says; cvc5 is given none. A @Z3_MEMORY_MB@ that is
-- not a whole number from 1 to 'maxMemoryMB' is a hard failure, as a @Z3_EXE@
-- that names nothing is: the limit was asked for, and is not guessed at.
memoryLimit :: SolverKind -> IO (Either Text (Maybe Int))
memoryLimit = \case
  Cvc5 -> pure (Right Nothing)
  Z3 -> lookupEnv (Text.unpack z3MemoryEnv) <&> \case
    Nothing -> Right (Just z3MemoryMB)
    Just "" -> Right (Just z3MemoryMB)
    Just s
      | all isDigit s, length s <= 7, let n = read s :: Int, n >= 1, n <= maxMemoryMB -> Right (Just n)
      | otherwise -> Left (z3MemoryEnv <> " is set to " <> Text.pack s <> ", which is not a whole number of megabytes from 1 to " <> tshow maxMemoryMB)

-- | The largest memory limit @Z3_MEMORY_MB@ may set: 1 TB.
maxMemoryMB :: Int
maxMemoryMB = 1048576

-- | z3 at its memory limit prints @(error "out of memory")@, on standard error
-- (and the row reads it there); on standard output is read too. cvc5, when it
-- cannot allocate, dies of @std::bad_alloc@ (status 134, on standard error);
-- that is read as running out of memory too.
outOfMemory :: Text -> Bool
outOfMemory t = Text.isInfixOf "(error \"out of memory\")" t || Text.isInfixOf "std::bad_alloc" t

memoryText :: Maybe Int -> Text
memoryText = \case
  Just mb -> "the solver ran out of memory (limit " <> tshow mb <> " MB)"
  Nothing -> "the solver ran out of memory (l4 prove gives it no limit)"

-- | What to say of a solver that has given no answer, though it ran: it
-- crashed, was killed, stopped at a limit it enforces on itself, or printed
-- nothing. @out@ is what it printed on standard output, @err@ on standard error.
describeExit :: ExitCode -> String -> String -> Text
describeExit code err out =
  "the solver " <> what <> printed <> (if Text.null why then "" else ": " <> why)
 where
  what = case code of
    ExitFailure n | n < 0 -> "was killed by signal " <> tshow (negate n)
                  | otherwise -> "exited with status " <> tshow n
    ExitSuccess -> "exited normally"
  printed | Text.null (Text.strip (Text.pack out)) = " and printed nothing"
          | otherwise = " after printing part of an answer"
  why = Text.take 200 (oneLine (Text.pack err))

-- | Did the solver stop on a signal, or with a status that is neither 0 nor 1?
-- z3 exits 1 after the @(error ...)@ it prints beside an @unsat@ (the script's
-- closing get-value has no model to read, measured on z3 4.16.0), so 0 and 1
-- are statuses of a solver that answered; 101 is its out-of-memory status, and
-- 134 and 139 are an abort and a segmentation fault.
stoppedAbnormally :: ExitCode -> Bool
stoppedAbnormally = \case
  ExitSuccess -> False
  ExitFailure n -> n < 0 || n >= 2

readSolverKind :: String -> Either String SolverKind
readSolverKind = \case
  "z3" -> Right Z3
  "cvc5" -> Right Cvc5
  other -> Left ("unknown solver " <> other <> ": the solvers are z3 and cvc5")

-- | Where a solver is: its variable first (a path that does not exist is a
-- hard failure, 'Left'), then, for z3, the one shipped beside this program,
-- then its name on @PATH@ ('Right' 'Nothing' when it is in neither place).
locateSolver :: SolverKind -> IO (Either Text (Maybe FilePath))
locateSolver k = do
  configured <- lookupEnv (Text.unpack (kindEnv k))
  case configured of
    Just p | not (null p) -> do
      ok <- doesFileExist p
      pure (if ok then Right (Just p) else Left (kindEnv k <> " is set to " <> Text.pack p <> ", which does not exist"))
    _ -> do
      let name = Text.unpack (kindName k)
      shipped <- case k of
        Z3 -> besideProgram name
        Cvc5 -> pure Nothing
      Right <$> maybe (onPath name) (pure . Just) shipped

-- | The executable of this name in the folder that holds this program, with
-- links followed: the VS Code extension ships the z3 that l4-ide pins
-- (@etc/z3.pin@) beside @l4@ and @jl4-lsp@, so that the l4 a link on @PATH@
-- points to finds it too. That folder is the installer's, not the user's,
-- unlike the current directory.
besideProgram :: String -> IO (Maybe FilePath)
besideProgram name =
  try (getExecutablePath >>= canonicalizePath) >>= \case
    Left (_ :: IOException) -> pure Nothing
    Right exe -> listToMaybe <$> findExecutablesInDirectories [takeDirectory exe] name

-- | The first executable of this name in a directory on @PATH@, and nowhere
-- else (with @.exe@ added on Windows). Not 'System.Directory.findExecutable':
-- on Windows that looks in the current directory before @PATH@, so a
-- @z3.exe@ left in a folder of rules would be run by whoever runs @l4 prove@
-- there.
onPath :: String -> IO (Maybe FilePath)
onPath name = do
  dirs <- getSearchPath
  listToMaybe <$> findExecutablesInDirectories dirs name

-- | Ask the solver at this path for its version, and wrap it, with its
-- memory limit read now (a bad @Z3_MEMORY_MB@ fails here, before z3 is run).
openSolver :: SolverKind -> FilePath -> IO (Either Text Solver)
openSolver k exe = memoryLimit k >>= \case
  Left why -> pure (Left why)
  Right limit -> do
    r <- try (runBounded versionSeconds exe ["--version"] "")
    case r of
      Left (e :: IOException) -> pure (Left ("could not run " <> Text.pack exe <> ": " <> Text.pack (show e)))
      Right Nothing -> pure (Left ("could not run " <> Text.pack exe <> ": it did not answer --version within " <> tshow versionSeconds <> " s"))
      Right (Just (_, out, _)) -> pure $ Right Solver
        { solverName = kindName k
        -- z3 says "Z3 version 4.15.4 - 64 bit"; the word size says nothing here
        , solverVersion = Text.strip (Text.replace " - 64 bit" "" (Text.pack (takeWhile (/= '\n') out)))
        , solverRun = \secs script -> do
            -- the time limit is kept here, by stopping the process, not in the
            -- script, which stays one that every solver reads
            res <- try (runBounded secs exe (kindArgs k limit secs) (Text.unpack script))
            pure case res of
              Right Nothing -> Left ("timeout after " <> Text.pack (show secs) <> "s")
              Left (e :: IOException) -> Left ("the solver failed: " <> Text.pack (show e))
              Right (Just (code, out', err'))
                -- How z3 stopped is read before what it printed, since a solver
                -- that died has not answered, whatever it got as far as printing:
                -- `sat` and then a crash is not a `sat`, `unsat` and then a crash
                -- is not an `unsat`, and part of a model is no model.
                -- For z3, a crash, a status other than 0 and 1, and an exit with
                -- status 0 that prints nothing are each no answer, and the next
                -- solver is asked. This is z3's rule, measured on z3 4.16.0 (it exits 1 after
                -- `unsat`). cvc5's exit statuses are UNMEASURED here, so cvc5 is
                -- read as it was before the rule: a failure status with nothing
                -- printed is no answer, and what is printed is read as it is,
                -- whatever the status (what cannot be read, or says unknown, or
                -- is nothing at status 0, is no answer by 'readReply'). If a real
                -- cvc5 exits with some other status after `unsat`, that is how it
                -- would be answered.
                | outOfMemory (Text.pack err') || outOfMemory (Text.pack out') -> Left (memoryText limit)
                | k == Z3, stoppedAbnormally code -> Left (describeExit code err' out')
                | Text.null (Text.strip (Text.pack out')), k == Z3 || code /= ExitSuccess -> Left (describeExit code err' out')
                | otherwise -> Right (Text.pack out')
        }

-- | How long a solver has to say its version.
versionSeconds :: Int
versionSeconds = 10

-- | Run a program on this standard input for at most this many seconds: what
-- it printed and how it exited, or 'Nothing' if it was still running then, in
-- which case it is stopped. If the caller is interrupted while waiting (a
-- cancelled request), the program is stopped too.
--
-- Not 'System.Process.readProcessWithExitCode' under 'timeout'. On Windows,
-- the threads that read the program's output block in calls that the runtime
-- cannot interrupt, and that function's clean-up waits for them before it stops
-- the program. A solver that never answered therefore held its request, and its
-- analysis slot, until it exited by itself, whatever the timeout or a cancel
-- said. Here the output is read, the input written and the exit awaited on
-- threads of their own, and the caller waits only on 'MVar's, which a timeout
-- or a cancel interrupts at once on every platform. The program is stopped
-- first, and that ends the reads; nothing waits for them.
--
-- The exit is awaited only once the program has closed its output.
-- 'waitForProcess' is a blocking foreign call: in a program built without
-- @-threaded@, such as @l4@, it stops every thread until the program exits.
-- Called any earlier, it could stop the thread that writes the input before
-- the write is done: the solver would wait for its input, @l4@ for the
-- solver, and the timeout could not fire.
runBounded :: Int -> FilePath -> [String] -> String -> IO (Maybe (ExitCode, String, String))
runBounded secs exe args input = mask \restore -> do
  started <- createProcess (proc exe args) { std_in = CreatePipe, std_out = CreatePipe, std_err = CreatePipe }
  case started of
    (Just hin, Just hout, Just herr, ph) -> do
      out <- onItsOwn (hGetContents' hout)
      err <- onItsOwn (hGetContents' herr)
      _ <- onItsOwn (try @IOException (hPutStr hin input) *> try @IOException (hClose hin))
      exit <- onItsOwn (readMVar out *> readMVar err *> waitForProcess ph)
      let stop = terminateProcess ph
      r <- restore (timeout (secs * 1000000) ((,,) <$> result exit <*> result out <*> result err)) `onException` stop
      when (isNothing r) stop
      pure r
    (_, _, _, ph) -> do
      terminateProcess ph
      throwIO (userError ("could not open pipes to " <> exe))
 where
  onItsOwn :: IO a -> IO (MVar (Either SomeException a))
  onItsOwn act = do
    v <- newEmptyMVar
    _ <- forkIOWithUnmask \unmask -> try (unmask act) >>= putMVar v
    pure v
  result :: MVar (Either SomeException a) -> IO a
  result v = readMVar v >>= either throwIO pure

-- | @Z3_EXE@ first (a path that does not exist is a hard failure), then @z3@
-- on @PATH@.
findZ3 :: IO (Either Text Solver)
findZ3 = locateSolver Z3 >>= \case
  Left why -> pure (Left why)
  Right Nothing -> pure (Left "no SMT solver found: set Z3_EXE or put z3 on PATH")
  Right (Just exe) -> openSolver Z3 exe

-- | 'findZ3' for a command that runs without a solver: 'Right Nothing' when
-- none is found, but a @Z3_EXE@ that names nothing, or a z3 that cannot be
-- run, is still a failure.
lookForZ3 :: IO (Either Text (Maybe Solver))
lookForZ3 = locateSolver Z3 >>= \case
  Left why -> pure (Left why)
  Right Nothing -> pure (Right Nothing)
  Right (Just exe) -> fmap Just <$> openSolver Z3 exe

-- | The solvers a run asks, in order: the first about every obligation, the
-- second only about those the first gave no answer to.
data Chain = Chain
  { chFirst  :: Solver
  , chSecond :: Maybe Second
  }

data Second = Second
  { scGet  :: IO (Either Text Solver)
    -- ^ the solver, found the first time it is needed; 'Left' says why it
    -- cannot be asked, in the words of the report's last line
  , scPeek :: IO (Maybe (Either Text Solver))
    -- ^ what 'scGet' found, without looking
  }

-- | The solvers for @--solver@'s list. Each named solver must be found. With
-- no @--solver@, z3 must be found and cvc5 is optional: it is looked for only
-- once an obligation needs it, so a run z3 answers starts no cvc5, but a
-- @CVC5_EXE@ that names nothing is a hard failure at once, as @Z3_EXE@'s is.
resolveChain :: Surface -> [SolverKind] -> IO (Either Text Chain)
resolveChain surface = \case
  [] -> do
    mz3 <- findZ3
    mcvc5 <- locateSolver Cvc5
    case (mz3, mcvc5) of
      (Left why, _) -> pure (Left why)
      (_, Left why) -> pure (Left why)
      (Right z3, Right mexe) -> do
        -- several questions may need it at once, and it is started once
        ref <- newMVar Nothing
        let find' = case mexe of
              Nothing -> pure (Left ("none found (set " <> kindEnv Cvc5 <> " or put cvc5 on PATH)"))
              Just exe -> first (\why -> "none (" <> why <> ")") <$> openSolver Cvc5 exe
            get' = modifyMVar ref \known -> do
              found <- maybe find' pure known
              pure (Just found, found)
        pure (Right (Chain z3 (Just (Second get' (readMVar ref)))))
  kinds -> do
    found <- traverse named kinds
    pure case sequence found of
      Left why -> Left why
      Right (s : more) -> Right (Chain s (case more of
        (s2 : _) -> Just (Second (pure (Right s2)) (pure (Just (Right s2))))
        [] -> Nothing))
      Right [] -> Left "no solver was named"
 where
  named k = locateSolver k >>= \case
    Left why -> pure (Left why)
    Right Nothing -> pure (Left (surface.option "solver" <> " " <> kindName k <> " was asked for, but no " <> kindName k
                                 <> " was found: set " <> kindEnv k <> " or put " <> kindName k <> " on PATH"))
    Right (Just exe) -> openSolver k exe

-- | A solver named twice in @--solver@'s list.
twiceNamed :: [SolverKind] -> Maybe SolverKind
twiceNamed ks = listToMaybe [ k | (k, n) <- [ (k, length (filter (== k) ks)) | k <- nub ks ], n > 1 ]

tshow :: Show a => a -> Text
tshow = Text.pack . show

-- | How many solvers run at once, as each may take a core and the memory its
-- limit allows: half the cores, and four at most.
askingAtOnce :: IO Int
askingAtOnce = (\cores -> max 1 (min 4 (cores `div` 2))) <$> getNumProcessors

-- | So many at a time, for many short questions to be asked in one run.
chunksOf :: Int -> [a] -> [[a]]
chunksOf _ [] = []
chunksOf k xs = let (a, b) = splitAt k xs in a : chunksOf k b
