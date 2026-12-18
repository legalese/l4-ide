-- | What a stand-in solver answers. The tests of @l4 prove@ write it with
-- 'show', and @l4-solver-stub@, the stand-in, reads it with 'read'.
module CliTest.StubReply (StubReply (..)) where

-- | What a stub solver does with a script.
data StubReply
  = Says String Int  -- ^ print this, then exit with this status
  | SaysOnStderr String Int -- ^ print this on standard error and nothing on standard output
  | SaysBoth String String Int -- ^ print the first on standard output, the second on standard error, and exit with this status
  | Hangs            -- ^ never answer, so that the driver's --timeout fires
  | ByPosition [(String, StubReply)] StubReply
    -- ^ the reply paired with the first text the script contains, else the
    -- last; a script's first line names its #ASSERT's position, so
    -- @"f.l4:7:"@ picks the obligation on line 7
  deriving stock (Show, Read)
