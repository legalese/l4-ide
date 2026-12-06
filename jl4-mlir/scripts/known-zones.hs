{-# LANGUAGE OverloadedStrings #-}
-- | Prints the block that sits between the BEGIN GENERATED and END GENERATED
-- markers of runtime/jl4-runtime.mjs: the time zone names the interpreter reads
-- (what @knownTZ@ in jl4-core/src/L4/Print.hs accepts), and those whose clocks
-- change during 2037 (what @zoneDataEndsEarly@ in
-- jl4-core/src/L4/EvaluateLazy/Machine.hs decides: the offset differs on some
-- day sampled through 2037, or at its last second).
--
-- Run from the repository root, and put the output between the markers, then
-- run Prettier on the runtime:
--
-- > cabal exec -v0 -- runghc jl4-mlir/scripts/known-zones.hs
--
-- A test in jl4-mlir/test/Main.hs ("WASM runtime time zone list matches the
-- interpreter's") fails when the block and the list differ. The list moves with
-- the tzdata package the program is built with.
module Main (main) where

import qualified Data.ByteString.Char8 as B
import Data.List (sort)
import qualified Data.Time.Zones as TZ
import Data.Time.Zones.All (TZLabel, toTZName, tzByLabel)

-- | POSIX seconds of 2037-01-01T00:00:00Z and of 2038-01-01T00:00:00Z.
startOf2037, endOf2037 :: Int
startOf2037 = 2114380800
endOf2037 = 2145916800

changesDuring2037 :: TZLabel -> Bool
changesDuring2037 l = or (zipWith (/=) offsets (drop 1 offsets))
  where
    tz = tzByLabel l
    offsets = [TZ.diffForPOSIX tz (fromIntegral t) | t <- [startOf2037, startOf2037 + 86400 .. endOf2037 - 1] ++ [endOf2037 - 1]]

-- | Names packed into lines of at most 76 characters.
wrap :: [String] -> [String]
wrap = go ""
  where
    go acc [] = [acc | not (null acc)]
    go acc (n : ns)
      | null acc = go n ns
      | length acc + 1 + length n > 76 = acc : go n ns
      | otherwise = go (acc ++ " " ++ n) ns

block :: String -> [String] -> [String]
block name names =
  ["const " ++ name ++ " = ["] ++ ["  " ++ show l ++ "," | l <- wrap names] ++ ["].join(\" \").split(\" \");"]

main :: IO ()
main = do
  let labels = [minBound .. maxBound] :: [TZLabel]
      nameOf = B.unpack . toTZName
      known = sort (map nameOf labels)
      changing = sort [nameOf l | l <- labels, changesDuring2037 l]
  mapM_ putStrLn (block "KNOWN_ZONE_NAMES" known)
  mapM_ putStrLn (block "ZONE_NAMES_CHANGING_IN_2037" changing)
