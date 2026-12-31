-- | How long, and in how much memory, an analysis lets one evaluation run. A
-- rule that calls itself with no end takes about a gigabyte more each second, so
-- a time limit alone is not enough.
--
-- The caller forces the result inside, so that no work escapes the limits. An
-- evaluation runs in a thread of its own: a value whose evaluation was stopped
-- halfway looks, to the thread that was working it out, like one that needs
-- itself.
module LSP.L4.Analysis.Limits
  ( Stopped (..)
  , allocating
  , keeping
  ) where

import Base
import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (race, wait, withAsync)
import Control.Exception (AllocationLimitExceeded (..), finally, try)
import Data.Either (isLeft)
import Data.Int (Int64)
import GHC.Stats (GCDetails (..), RTSStats (..), getRTSStats, getRTSStatsEnabled)
import System.Mem (performMajorGC, disableAllocationLimit, enableAllocationLimit, getAllocationCounter, setAllocationCounter)
import System.Timeout (timeout)

data Stopped = OutOfTime | OutOfMemory
  deriving stock (Eq, Show)

-- | Run an evaluation for so many seconds at most, and until it has allocated so
-- many bytes; and say how many it did. That bounds the memory too, and it stops
-- the same evaluations on every machine, but it also stops one that only takes
-- long.
allocating :: Int64 -> Double -> IO a -> IO (Either Stopped a, Int64)
allocating bytes seconds act = do
  used <- newIORef 0
  result <- withAsync (run used) wait
  (result,) <$> readIORef used
 where
  run used = try (counted used (inTime seconds act)) >>= \case
    Left AllocationLimitExceeded -> pure (Left OutOfMemory)
    Right r -> pure r
  counted used go = do
    setAllocationCounter bytes
    enableAllocationLimit
    go `finally` (disableAllocationLimit >> getAllocationCounter >>= writeIORef used . (bytes -))

-- | Run an evaluation for so many seconds at most, and until the program keeps
-- so many bytes more than before.
keeping :: Int64 -> Double -> IO a -> IO (Either Stopped a)
keeping bytes seconds act = getRTSStatsEnabled >>= \case
  False -> withAsync (inTime seconds act) wait
  True -> do
    before <- kept
    result <- either id id <$> race (Left OutOfMemory <$ grownPast (before + bytes)) (inTime seconds act)
    -- what it kept is let go at once, so that it is not counted as kept before
    -- the next one
    when (isLeft result) performMajorGC
    pure result
 where
  kept = fromIntegral . gcdetails_live_bytes . gc <$> getRTSStats
  grownPast most = do
    threadDelay 50000
    now <- kept
    if now > most then pure () else grownPast most

inTime :: Double -> IO a -> IO (Either Stopped a)
inTime seconds act = maybe (Left OutOfTime) Right <$> timeout (ceiling (seconds * 1000000)) act
