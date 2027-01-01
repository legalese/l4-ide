-- | How far L4 goes with what can grow without end, before it stops and says
-- so. All of it follows from one number, which @--max-memory@ sets.
module L4.Limits
  ( Limits (..)
  , limitsFor
  , usualLimits
  , usualMemory
  , mostMemory
  ) where

import Base

data Limits = MkLimits
  { maxObligations :: !Int
    -- ^ How many obligations of a contract may be in force at once. A contract
    -- that people wrote to be kept has a handful; one whose obligations double
    -- each time round has millions after a few dozen, and no list of them can be
    -- read, or held in memory.
  , maxFrameDepth :: !Int
    -- ^ How many frames the abstract machine's stack may have, as a backstop
    -- against runaway recursion. It is generous, because rules that recurse
    -- deeply and do end rely on it. The environment variable
    -- @JL4_MAX_FRAME_DEPTH@ sets another, so that a test can reach it without a
    -- million frames.
  , maxMissingBranches :: !Int
    -- ^ How many missing branches one CONSIDER is told of. A record of several
    -- fields, each with several values, can leave open more than anyone would
    -- write. The warning says where its list stops.
  , maxMissingClauses :: !Int
    -- ^ How many missing clauses the clauses' engine lists before it gives up
    -- ('L4.TypeCheck.uncoveredRows').
  , maxClauseSteps :: !Int
    -- ^ How many steps it may take to find them, per tier.
  }
  deriving stock (Eq, Generic, Show)
  deriving anyclass (NFData)

-- | The limits for about this much memory, in megabytes, for each of them. They
-- do not bound the memory of the program: a large file takes more, and so do two
-- rules that each come near a limit.
--
-- Measured on 2027-01-01 at 'usualMemory', on an Apple M5: 2000 obligations take
-- 230 MB, 200 missing branches over eight fields 440 MB and over five 255 MB, and
-- a million frames 525 MB. Each grows in proportion.
--
-- The clauses' engine is silent when it gives up, and what it lists is small, so
-- its two limits only go up.
limitsFor :: Int -> Limits
limitsFor megabytes = MkLimits
  { maxObligations     = 4 * megabytes
  , maxFrameDepth      = 2000 * megabytes
  , maxMissingBranches = max 1 (2 * megabytes `div` 5)
  , maxMissingClauses  = max 64 (64 * megabytes `div` usualMemory)
  , maxClauseSteps     = max 10_000 (20 * megabytes)
  }

usualLimits :: Limits
usualLimits = limitsFor usualMemory

-- | In megabytes.
usualMemory :: Int
usualMemory = 500

-- | The most that can be asked for, in megabytes: a terabyte.
mostMemory :: Int
mostMemory = 1_048_576
