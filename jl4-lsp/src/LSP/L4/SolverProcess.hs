{-# LANGUAGE CPP #-}

-- | Running a solver so that it ends when the program that asks it does: the
-- one place that starts z3, cvc5 and Axeyum, for the @l4@ commands and for the
-- language server (legalese/l4-ide#1275).
--
-- 'System.Process.readProcessWithExitCode' ends the program it started when an
-- exception reaches it: a time limit, or Ctrl-C. That leaves ways for a solver
-- to be left running, using a processor until somebody finds it. A program can
-- be ended by a signal that raises no exception: SIGTERM, from an editor, a CI
-- job or @timeout@, and SIGHUP, when its terminal is closed. Its main thread
-- can come to its end while another waits for a solver, as the language
-- server's does when the editor quits. And the program named as the solver may
-- be a script that starts it, which outlives the script.
--
-- So, on macOS and Linux, each solver is started in a process group of its
-- own, and the group is ended at the time limit, when the caller is
-- interrupted (a cancelled request), on SIGINT, SIGTERM and SIGHUP, and at the
-- end of 'endingSolvers'. What is left:
--
-- * SIGKILL cannot be caught, not even one sent to the whole group this
--   program is in, which the solver is no longer in. Only the limit the solver
--   itself is given ends it then (@kindArgs@ in "L4.Cli.Prove" and in
--   "LSP.L4.Analysis.Solver").
-- * What a script starts in yet another group is not reached: a solver run
--   under @timeout@, unless the script does that with @exec@. Nor is one that
--   a script has running elsewhere, in a container or on another machine: the
--   script is not asked to stop, so it cannot pass that on.
-- * Ctrl-Z stops this program and not the solver, which works on until its limit.
--
-- Windows has no such groups or signals. There the one process is ended, at
-- the limit, on an interruption and at the end of 'endingSolvers'.
module LSP.L4.SolverProcess (runSolver, endingSolvers) where

import Control.Concurrent (forkIOWithUnmask, threadDelay)
import Control.Concurrent.MVar
import Control.Exception
import Control.Monad (forever, unless, when)
import Data.Foldable (sequenceA_)
import qualified Data.IntMap.Strict as IntMap
import Data.IORef
import Data.Maybe (isNothing)
import Foreign.C.Error (Errno (..), ePIPE)
import GHC.IO.Exception (IOErrorType (ResourceVanished), IOException (..))
import System.Exit (ExitCode (..))
import System.IO (Handle, hClose, hGetContents', hPutStr)
import System.IO.Unsafe (unsafePerformIO)
import System.Process
import System.Timeout (timeout)
#if !defined(mingw32_HOST_OS)
import Control.Monad (void)
import Foreign.C.Types (CInt (..))
import Foreign.Marshal.Alloc (allocaBytes)
import Foreign.Ptr (IntPtr, Ptr, castPtr, nullPtr)
import Foreign.Storable (peek)
import System.IO (hFlush, stdout)
import System.Posix.Process (exitImmediately)
import System.Posix.Signals
#endif

-- | Run a program on this standard input for at most this many seconds: how it
-- exited and what it printed on standard output and standard error, or
-- 'Nothing' if it was still running then, in which case it is ended.
--
-- The output is read, the input written and the exit awaited on threads of
-- their own, and the caller waits only on 'MVar's, which a time limit or a
-- cancel interrupts at once on every platform. On Windows the threads that
-- read block in calls that the runtime cannot interrupt, and
-- 'System.Process.readProcessWithExitCode' waits for them before it ends the
-- program: a solver that never answered held its caller until it exited by
-- itself. Here the program is ended first, and that ends the reads; nothing
-- waits for them.
runSolver :: Int -> FilePath -> [String] -> String -> IO (Maybe (ExitCode, String, String))
runSolver secs exe args input = mask \restore -> do
  (number, stop, (hin, hout, herr, ph)) <- enlist (start exe args)
  out <- onItsOwn (hGetContents' hout)
  err <- onItsOwn (hGetContents' herr)
  -- a solver that stopped before it had read the script is read by what it printed
  sent <- onItsOwn (unlessBroken (hPutStr hin input) *> unlessBroken (hClose hin))
  exit <- onItsOwn (readMVar out *> readMVar err *> exitCodeOf ph)
  let told = (,,) <$> (result sent *> result exit) <*> result out <*> result err
  r <- restore (timeout (secs * 1000000) told) `onException` (stop *> discharge number)
  when (isNothing r) stop
  discharge number
  pure r
 where
  onItsOwn :: IO a -> IO (MVar (Either SomeException a))
  onItsOwn act = do
    v <- newEmptyMVar
    _ <- forkIOWithUnmask \unmask -> try (unmask act) >>= putMVar v
    pure v
  result :: MVar (Either SomeException a) -> IO a
  result v = readMVar v >>= either throwIO pure
  unlessBroken = handleJust (\e -> if isBrokenPipe e then Just () else Nothing) pure
  -- not 'waitForProcess': in a program linked without @-threaded@, that stops
  -- everything else, the time limit and the signals' handlers included. @l4@ is
  -- linked with it, but a program built with its extensions need not be.
  exitCodeOf ph = getProcessExitCode ph >>= maybe (threadDelay 1000 *> exitCodeOf ph) pure

isBrokenPipe :: IOException -> Bool
isBrokenPipe e = ioe_type e == ResourceVanished && fmap Errno (ioe_errno e) == Just ePIPE

-- | The solvers at work in this program, each with what ends it.
data AtWork = AtWork
  { latest :: Int
  , stops  :: IntMap.IntMap (IO ())
  , undo   :: IO ()       -- ^ puts the signals back, once no solver is at work
  }

-- | One for the program, as signals are.
atWork :: MVar AtWork
atWork = unsafePerformIO (newMVar (AtWork 0 IntMap.empty (pure ())))
{-# NOINLINE atWork #-}

-- | Is this program on its way out? Beside the list and not in it, so that
-- what waits its turn to start a solver sees it at once, and starts none.
leaving :: IORef Bool
leaving = unsafePerformIO (newIORef False)
{-# NOINLINE leaving #-}

-- | Start a solver and put it on the list, in one step: a program on its way
-- out either sees it there or lets it not be started.
enlist :: IO (IO (), a) -> IO (Int, IO (), a)
enlist begin = do
  begun <- modifyMVar atWork \now -> readIORef leaving >>= \case
    True -> pure (now, Nothing)
    False -> do
      handled <- if IntMap.null now.stops then handleSignals else pure now.undo
      (stop, a) <- begin `onException` when (IntMap.null now.stops) handled
      let n = now.latest + 1
      pure (AtWork { latest = n, stops = IntMap.insert n stop now.stops, undo = handled }, Just (n, stop, a))
  maybe forNoLonger pure begun

-- | Take a solver that has ended, or been ended, off the list. In a program on
-- its way out this never returns: seeing the solver gone, @l4@ would go on to
-- its next question, or exit with a report, in the moment before the signal
-- ends it.
discharge :: Int -> IO ()
discharge n = uninterruptibleMask_ do
  goOn <- modifyMVar atWork \now -> readIORef leaving >>= \case
    True -> pure (now, False)
    False -> do
      let left = IntMap.delete n now.stops
      when (IntMap.null left) now.undo
      pure (now { stops = left }, True)
  unless goOn forNoLonger

forNoLonger :: IO a
forNoLonger = uninterruptibleMask_ (forever (threadDelay 1_000_000))

-- | End every solver at work, and let no other start. Has this been done before?
endAll :: IO Bool
endAll = do
  before <- atomicModifyIORef' leaving (True,)
  withMVar atWork \now -> sequenceA_ now.stops
  pure before

-- | Do this, and then end every solver still at work: for a program whose main
-- thread can end while another waits for a solver. No solver can be started
-- afterwards, so it is for the whole of a program's @main@, or for a command
-- that is the last thing a program does (@l4 prove@, @l4 coverage@ and
-- @l4 export catala@).
--
-- A solver that is none is on the list meanwhile, so that the signals are
-- handled here all the time. In a program linked with @-threaded@, the runtime
-- can lose a signal that comes just as a handler is put in place or taken away,
-- and also, more rarely, one that comes while a program is started in a group
-- of its own. So this makes the loss rarer and does not end it: 4 of 700
-- signals sent back to back, to very short solvers, went unheeded (GHC 9.10.3,
-- macOS, 2026-12-24).
endingSolvers :: IO a -> IO a
endingSolvers act = (enlist (pure (pure (), ())) *> act) `finally` endAll

#if defined(mingw32_HOST_OS)
start :: FilePath -> [String] -> IO (IO (), (Handle, Handle, Handle, ProcessHandle))
start exe args = do
  (hin, hout, herr, ph) <- piped (proc exe args)
  pure (terminateProcess ph, (hin, hout, herr, ph))

handleSignals :: IO (IO ())
handleSignals = pure (pure ())
#else
start :: FilePath -> [String] -> IO (IO (), (Handle, Handle, Handle, ProcessHandle))
start exe args = do
  (hin, hout, herr, ph) <- piped (proc exe args) { create_group = True }
  group <- getPid ph
  -- SIGKILL at once, with no request to stop before it: a solver has nothing to
  -- put in order, and this program could be killed while it waited for one to
  pure (mapM_ (quietly . signalProcessGroup sigKILL) group, (hin, hout, herr, ph))

-- | Make SIGINT, SIGTERM and SIGHUP end the solvers first, and then this
-- program, as the signal would have; gives back what undoes that. A signal
-- that this process ignores is left alone: under @nohup@, SIGHUP must not end it.
--
-- The runtime's own answer to SIGINT is an exception in the main thread, and it
-- would do, but for a second Ctrl-C, which ends the program before the main
-- thread has come to the solver. The runtime lets the second one do that so that
-- a program that does not heed the first can be stopped, so it is put back like
-- that: 'CatchOnce'.
handleSignals :: IO (IO ())
handleSignals = sequenceA_ <$> traverse endsBoth [sigINT, sigTERM, sigHUP]
 where
  endsBoth sig = isIgnored sig >>= \case
    True -> pure (pure ())
    False -> do
      old <- installHandler sig (Catch (both sig)) Nothing
      let before = case old of
            Catch interrupt | sig == sigINT -> CatchOnce interrupt
            _ -> old
      pure (void (installHandler sig before Nothing))
  both sig = do
    again <- endAll
    -- What has been reported so far, as the exception would have let out. Not
    -- for a second signal: the first may be held up here, with nobody reading.
    unless (again || sig /= sigINT) (quietly (hFlush stdout))
    void (installHandler sig Default Nothing)
    raiseSignal sig
    -- still here: Linux lets no signal end the first process of a container so
    exitImmediately (ExitFailure (128 + fromIntegral sig))

-- | Is this signal ignored? Asked of the system: what 'installHandler' gives
-- back is what this program last set, which is 'Default' where whoever started
-- it had the signal ignored. The handler is the first field of the answer, on
-- macOS and on Linux, and 1 is @SIG_IGN@.
isIgnored :: Signal -> IO Bool
isIgnored sig = allocaBytes 1024 \now -> do
  asked <- c_sigaction sig nullPtr now
  handler <- peek (castPtr now)
  pure (asked == 0 && handler == (1 :: IntPtr))

foreign import ccall unsafe "sigaction" c_sigaction :: CInt -> Ptr () -> Ptr () -> IO CInt

quietly :: IO () -> IO ()
quietly = handle \(_ :: IOException) -> pure ()
#endif

-- | A process with a pipe on each of its three streams.
piped :: CreateProcess -> IO (Handle, Handle, Handle, ProcessHandle)
piped cp = createProcess cp { std_in = CreatePipe, std_out = CreatePipe, std_err = CreatePipe } >>= \case
  (Just hin, Just hout, Just herr, ph) -> pure (hin, hout, herr, ph)
  (_, _, _, ph) -> terminateProcess ph *> ioError (userError "a solver was started without its pipes")
