{-# LANGUAGE CPP #-}

-- | Tests of how a program ends by SIGHUP, run where SIGHUP is ignored.
module CliTest.HangupHeard (withHangupHeard) where

#if !defined(mingw32_HOST_OS)
import Control.Exception (bracket_)
import System.Posix.Signals (Handler (..), installHandler, sigHUP)
import System.Process (readProcessWithExitCode)
#endif

-- | Do this with SIGHUP at its default in this process, and so in what it
-- starts, and then put it back. Tests run under @nohup@, as on a build machine,
-- are started with SIGHUP ignored, and hand that on, so that a program whose
-- end by SIGHUP is tested would never see the signal. A shell in between cannot
-- undo that: it may not reset a signal that was ignored when it started.
withHangupHeard :: IO a -> IO a
#if defined(mingw32_HOST_OS)
withHangupHeard = id
#else
withHangupHeard act = do
  -- asked of a child, because the runtime does not say that a signal came ignored
  (_, said, _) <- readProcessWithExitCode "sh" ["-c", "kill -HUP $$; echo ignored"] ""
  if null said
    then act
    else bracket_ (installHandler sigHUP Default Nothing) (installHandler sigHUP Ignore Nothing) act
#endif
