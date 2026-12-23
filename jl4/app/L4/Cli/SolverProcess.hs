{-# LANGUAGE CPP #-}

-- | Running a solver so that it ends when @l4@ does (legalese/l4-ide#1275).
--
-- 'System.Process.readProcessWithExitCode' ends the program it started when an
-- exception reaches it: the time limit, or Ctrl-C. That leaves two ways for a
-- solver to be left running, using a processor until somebody finds it. @l4@
-- can be ended by a signal that raises no exception: SIGTERM, from an editor,
-- a CI job or @timeout@, and SIGHUP, when its terminal is closed. And the
-- program named may be a script that starts the solver, which outlives it.
--
-- So the solver is started in a process group of its own, and the group is
-- ended at the time limit and on SIGINT, SIGTERM and SIGHUP. What is left:
--
-- * SIGKILL cannot be caught, not even one sent to the whole group @l4@ is in,
--   which the solver is no longer in. Only the limit the solver itself is
--   given ends it then ("L4.Cli.Prove", @kindArgs@).
-- * What a script starts in yet another group is not reached: a solver run
--   under @timeout@, unless the script does that with @exec@. Nor is one that
--   a script has running elsewhere, in a container or on another machine: the
--   script is not asked to stop, so it cannot pass that on.
-- * Ctrl-Z stops @l4@ and not the solver, which works on until its limit.
module L4.Cli.SolverProcess (runSolver) where

import System.Exit (ExitCode (..))
#if defined(mingw32_HOST_OS)
import System.Process (readProcessWithExitCode)
#else
import Control.Concurrent (forkIO, threadDelay)
import Control.Concurrent.MVar
import Control.Exception
import Control.Monad (forever, void, when)
import Data.Foldable (sequenceA_, traverse_)
import Data.IORef
import Foreign.C.Error (Errno (..), ePIPE)
import Foreign.C.Types (CInt (..))
import Foreign.Marshal.Alloc (allocaBytes)
import Foreign.Ptr (IntPtr, Ptr, castPtr, nullPtr)
import Foreign.Storable (peek)
import GHC.IO.Exception (IOErrorType (ResourceVanished), IOException (..))
import System.IO (hClose, hFlush, hGetContents, hPutStr, stdout)
import System.Posix.Process (exitImmediately)
import System.Posix.Signals
import System.Posix.Types (ProcessGroupID)
import System.Process
#endif

-- | The program, its arguments and its standard input, to its exit status,
-- standard output and standard error, as
-- 'System.Process.readProcessWithExitCode' gives them. One at a time: while it
-- runs, SIGINT, SIGTERM and SIGHUP are handled here. At any other time they end
-- @l4@ as they always did.
runSolver :: FilePath -> [String] -> String -> IO (ExitCode, String, String)
#if defined(mingw32_HOST_OS)
-- Windows has no process groups of this kind, and no such signals.
runSolver = readProcessWithExitCode
#else
runSolver exe args input = do
  started <- newEmptyMVar
  stage <- newIORef Running
  mask \restore ->
    bracket (traverse (endsBoth started stage) [sigINT, sigTERM, sigHUP]) (\undo -> finish stage *> sequenceA_ undo) \_ -> do
      (hin, hout, herr, ph) <- start `onException` putMVar started Nothing
      group <- getPid ph
      putMVar started group
      let tidy = void $ forkIO $ traverse_ (quietly . hClose) [hin, hout, herr]
      restore (converse hin hout herr ph)
        `onException` (traverse_ endGroup group *> waitForProcess ph)
        `finally` tidy
 where
  start = createProcess (proc exe args)
    { std_in = CreatePipe, std_out = CreatePipe, std_err = CreatePipe, create_group = True } >>= \case
      (Just hin, Just hout, Just herr, ph) -> pure (hin, hout, herr, ph)
      _ -> ioError (userError "a solver was started without its pipes")

  converse hin hout herr ph = do
    out <- collect hout
    err <- collect herr
    -- a solver that stopped before it had read the script is read by what it printed
    handleJust (\e -> if isBrokenPipe e then Just () else Nothing) pure (hPutStr hin input)
    handleJust (\e -> if isBrokenPipe e then Just () else Nothing) pure (hClose hin)
    out' <- out
    err' <- err
    code <- exitCodeOf ph
    pure (code, out', err')

  -- read to the end in a thread of its own, so that neither pipe can fill
  collect h = do
    done <- newEmptyMVar
    void $ forkIO $ try @SomeException (hGetContents h >>= \s -> s <$ evaluate (length s)) >>= putMVar done
    pure (takeMVar done >>= either throwIO pure)

  -- not 'waitForProcess': without @-threaded@, and @l4@ is linked without it,
  -- that stops everything else here, the time limit and the handlers included
  exitCodeOf ph = getProcessExitCode ph >>= maybe (threadDelay 1000 *> exitCodeOf ph) pure

-- | Who gets to say what comes next: this run, once its solver has ended, or
-- the signal that came before that.
data Stage = Running | Finished | Ending

-- | This run is over, unless a signal is ending @l4@. Then it never is: seeing
-- the solver gone, @l4@ would go on to its next question, or exit with a
-- report, in the moment before the signal ends it.
finish :: IORef Stage -> IO ()
finish stage = atomicModifyIORef' stage (\case Ending -> (Ending, True); _ -> (Finished, False)) >>= \case
  True -> uninterruptibleMask_ (forever (threadDelay 1_000_000))
  False -> pure ()

-- | Make this signal end the solver first, and then @l4@, as the signal would
-- have; gives back what undoes that. A signal that this process ignores is
-- left alone: under @nohup@, SIGHUP must not end it.
--
-- The runtime's own answer to SIGINT is an exception in the main thread, and it
-- would do, but for a second Ctrl-C, which ends @l4@ before the main thread has
-- come to the solver. The runtime lets the second one do that so that a program
-- that does not heed the first can be stopped, so it is put back like that: 'CatchOnce'.
endsBoth :: MVar (Maybe ProcessGroupID) -> IORef Stage -> Signal -> IO (IO ())
endsBoth started stage sig = isIgnored sig >>= \case
  True -> pure (pure ())
  False -> do
    old <- installHandler sig (Catch both) Nothing
    let before = case old of
          Catch interrupt | sig == sigINT -> CatchOnce interrupt
          _ -> old
    pure (void (installHandler sig before Nothing))
 where
  both = atomicModifyIORef' stage (\case Running -> (Ending, Running); now -> (now, now)) >>= \case
    Running -> do
      readMVar started >>= traverse_ endGroup
      -- what has been reported so far, as the exception would have let out
      when (sig == sigINT) (quietly (hFlush stdout))
      goOn
    Finished -> goOn
    -- the first signal may be held up, letting out a report that nobody reads
    Ending -> readMVar started >>= traverse_ endGroup >> goOn
  goOn = do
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

-- | SIGKILL at once, with no request to stop before it: a solver has nothing to
-- put in order, and @l4@ could be killed while it waited for one to.
endGroup :: ProcessGroupID -> IO ()
endGroup = quietly . signalProcessGroup sigKILL

quietly :: IO () -> IO ()
quietly = handle \(_ :: IOException) -> pure ()

isBrokenPipe :: IOException -> Bool
isBrokenPipe e = ioe_type e == ResourceVanished && fmap Errno (ioe_errno e) == Just ePIPE
#endif
