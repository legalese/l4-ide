{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
-- | Rule-use patterns for @l4 explore@ (legalese/l4-ide#1170 and its relatives).
--
-- A rule that is used twice, for two parties or for two purposes, must be
-- explored as the same two obligations written out are: the two graphs are
-- strongly bisimilar. Every fixture in @jl4/examples/explore/rule-use/@ names
-- contracts in pairs, @X used@ and @X written@, and this spec explores both and
-- compares the graphs: a state is told by whether it is terminal, breached and
-- by whom, an edge by its label. The two graphs must also agree on whether the
-- explorer says it did not draw something (an act refused or untried: what the
-- command line answers with exit status 2) and on whether a bound stopped it
-- (exit status 3). They are NOT compared on ledgers, residuals, the instants in
-- the tick labels (a merged state keeps its first representative's), the
-- @modals@ or @whose@ of an edge, or the order of a breach's blame.
--
-- Fixtures in @pending/@ are cases the explorer does not yet get right. The file
-- name starts with the issue (@1191-…@) and its first lines say HOW it fails:
-- @-- PENDING: loud@ when the graph that uses the rule says it left something
-- undrawn (the explorer names the obligation unread, exit status 2), and
-- @-- PENDING: silent@ when it says nothing, which is the worse failure. The case
-- is listed as pending; it FAILS the day the two graphs are bisimilar and agree
-- on what is left undrawn (a case may differ in that alone), so that
-- the file is moved up one directory and the case is enforced from then on, and
-- it FAILS the day it fails the other way, so that a case that turns from loud
-- into silent is noticed. An empty @pending/@ passes.
--
-- Why it exists: #1170 (one rule used for two parties draws only the first
-- party's acts), the second lookup in 'windowOf', #1191 and #1194 were all found
-- by exploring a rule used twice against the same obligations written out, and
-- all of them come from finding an obligation again by how it prints
-- (proposal-explorer-identity: specs/proposals/EXPLORER-IDENTITY.md).
module RuleUseSpec (spec) where

import Control.Monad (forM_, unless, when)
import Data.Char (isDigit)
import Data.List (isSuffixOf, sort)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.Text as Text
import qualified Data.Text.IO as Text
import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import System.Directory (doesDirectoryExist, doesFileExist, getCurrentDirectory, listDirectory)
import System.FilePath (takeDirectory, takeFileName, (</>))
import Test.Hspec

import L4.API.VirtualFS (checkWithImports, vfsFromList)
import L4.EvaluateLazy (resolveEvalConfig)
import L4.EvaluateLazy.Machine (emptyEnvironment)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.Lts.Explore
import L4.Lts.WhatIf (Rig (..))
import L4.TracePolicy (apiDefaultPolicy)

spec :: Spec
spec = do
  root <- runIO (getCurrentDirectory >>= findRoot)
  let dir = root </> "jl4/examples/explore/rule-use"
  passing <- runIO (fixtures True dir)
  notYet <- runIO (fixtures False (dir </> "pending"))
  describe "rule-use patterns: one rule used twice explores what the same obligations written out explore" do
    forM_ passing \ (file, src) ->
      forM_ (pairsOf file src) \ (used, written) ->
        it (file <> ": " <> Text.unpack used) do
          (g1, g2) <- both src used written
          unless (bisimilar g1 g2) $
            expectationFailure (Text.unpack (explain used written g1 g2))
          unless (signature g1 == signature g2) $
            expectationFailure
              (Text.unpack ("`" <> used <> "` says " <> Text.pack (show (signature g1)) <> " and `" <> written <> "` says "
                <> Text.pack (show (signature g2)) <> ": the graphs are bisimilar, but one of them leaves something undrawn or stops at a bound and the other does not"))
    forM_ notYet \ (file, src) ->
      forM_ (pairsOf file src) \ (used, written) ->
        it ("pending, legalese/l4-ide#" <> issueOf file <> ", " <> file <> ": " <> Text.unpack used) do
          (g1, g2) <- both src used written
          let how = if loud g1 then "loud" else "silent"
          if bisimilar g1 g2 && signature g1 == signature g2
            then expectationFailure
              (file <> ": the graphs are bisimilar now, and agree on what is left undrawn; move the file up out of pending/ so that the case is enforced")
            else if Just how /= declaredHow src
              then expectationFailure
                (file <> ": says `-- PENDING: " <> maybe "(nothing)" id (declaredHow src) <> "` but the graph that uses the rule is "
                  <> how <> " (" <> show (signature g1) <> "); " <> (if how == "silent" then "it got worse: it now says nothing about the obligation it drew wrongly" else "it got better: it now names what it did not draw") <> ", so the case is to be looked at, not just re-declared")
              else pendingWith ("legalese/l4-ide#" <> issueOf file <> ", " <> how <> ": " <> Text.unpack (explain used written g1 g2))

-- | The repository, found by walking up from the package directory.
findRoot :: FilePath -> IO FilePath
findRoot d = do
  found <- doesDirectoryExist (d </> "jl4/examples/explore/rule-use")
  if found then pure d
  else if takeDirectory d == d then fail "RuleUseSpec: jl4/examples/explore/rule-use was not found above the working directory"
  else findRoot (takeDirectory d)

-- | The .l4 files of a directory, sorted, with their text. The directory of
-- passing cases must exist and hold some: a case that is not there must not
-- pass. @pending/@ may be missing or empty, which is where the last case ends.
fixtures :: Bool -> FilePath -> IO [(FilePath, Text.Text)]
fixtures required d = do
  ok <- doesDirectoryExist d
  if not ok
    then if required then fail ("RuleUseSpec: missing directory " <> d) else pure []
    else do
      names <- sort . filter (".l4" `isSuffixOf`) <$> listDirectory d
      files <- filterM' (\ n -> doesFileExist (d </> n)) names
      when (required && null files) (fail ("RuleUseSpec: no .l4 file in " <> d))
      mapM (\ n -> (,) n <$> Text.readFile (d </> n)) files
  where
    filterM' p = fmap concat . mapM (\ x -> (\ b -> [ x | b ]) <$> p x)

-- | What a graph says about itself: whether the explorer left an act or an
-- obligation undrawn (refused or untried), and whether a bound stopped it.
signature :: Graph -> (Bool, Bool)
signature g = (loud g, not (null g.gCoverage.cvStops))

-- | The explorer said it did not draw something: the command line exits 2.
loud :: Graph -> Bool
loud g = not (null g.gCoverage.cvRefused) || not (null g.gCoverage.cvUntried)

-- | How a pending fixture says it fails: the word after @-- PENDING:@ in its first lines.
declaredHow :: Text.Text -> Maybe String
declaredHow src = case [ w | l <- take 12 (Text.lines src), Just w <- [Text.stripPrefix "-- PENDING:" l] ] of
  (w : _) -> Just (Text.unpack (Text.strip w))
  [] -> Nothing

-- | The issue a pending fixture names, from the digits its file name starts with.
issueOf :: FilePath -> String
issueOf = takeWhile isDigit . takeFileName

-- | The contracts @X used@ with their twins @X written@. A contract with no twin fails.
pairsOf :: FilePath -> Text.Text -> [(Text.Text, Text.Text)]
pairsOf file src = [ (n, twin n) | n <- names, " used" `Text.isSuffixOf` n ]
  where
    names = [ Text.takeWhile (/= '`') (Text.drop 1 l) | l <- Text.lines src, "`" `Text.isPrefixOf` l, "` MEANS" `Text.isInfixOf` l ]
    twin n =
      let t = Text.dropEnd (Text.length " used") n <> " written"
      in if t `elem` names then t else error (file <> ": `" <> Text.unpack n <> "` has no twin `" <> Text.unpack t <> "`")

fixedNow :: UTCTime
fixedNow = UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0)

-- | Explore the two named contracts of one fixture, from 0, with the default options.
both :: Text.Text -> Text.Text -> Text.Text -> IO (Graph, Graph)
both src used written = (,) <$> exploreNamed src used <*> exploreNamed src written

exploreNamed :: Text.Text -> Text.Text -> IO Graph
exploreNamed src name = do
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  r <- case checkWithImports (vfsFromList []) src of
    Left errs -> fail ("typecheck failed: " <> show errs)
    Right r -> pure r
  let rig = MkRig {rigConfig = cfg, rigEntityInfo = r.tcdEntityInfo, rigEnv = emptyEnvironment, rigModule = r.tcdModule}
      sites = readSitesOf r.tcdModule []
  start <- either (fail . Text.unpack) pure (startNamed r.tcdEntityInfo r.tcdModule name 0)
  explore defaultExploreOptions sites rig start >>= either (fail . Text.unpack) pure

-- | Strong bisimilarity of the initial states of two graphs: states carry
-- whether they are terminal, whether they are breached and by whom; edges carry
-- their label.
bisimilar :: Graph -> Graph -> Bool
bisimilar g1 g2 = final Map.! (1 :: Int, start1) == final Map.! (2, start2)
  where
    start1 = startOf g1
    start2 = startOf g2
    startOf g = case [ s.snId | s <- g.gStates, s.snDepth == 0 ] of
      (i : _) -> i
      [] -> 0
    nodes = [ (1, s.snId) | s <- g1.gStates ] <> [ (2, s.snId) | s <- g2.gStates ]
    label = Map.fromList
      ([ ((1, s.snId), stateLabel s) | s <- g1.gStates ] <> [ ((2, s.snId), stateLabel s) | s <- g2.gStates ])
    out = Map.fromListWith (<>)
      ([ ((1, t.tnFrom), [(t.tnLabel, (1, t.tnTo))]) | t <- g1.gTransitions ]
        <> [ ((2, t.tnFrom), [(t.tnLabel, (2, t.tnTo))]) | t <- g2.gTransitions ])
    stateLabel s = (s.snTerminal, s.snBlame /= Nothing, sort (maybe [] id s.snBlame))
    initial = number [ (n, label Map.! n) | n <- nodes ]
    final = refine initial
    refine blocks =
      let sigs = [ (n, (blocks Map.! n, Set.fromList [ (l, blocks Map.! t) | (l, t) <- Map.findWithDefault [] n out ])) | n <- nodes ]
          next = number sigs
      in if Set.size (Set.fromList (Map.elems next)) == Set.size (Set.fromList (Map.elems blocks)) then next else refine next
    number xs =
      let ids = Map.fromList (zip (Set.toList (Set.fromList (map snd xs))) [0 :: Int ..])
      in Map.fromList [ (n, ids Map.! k) | (n, k) <- xs ]

explain :: Text.Text -> Text.Text -> Graph -> Graph -> Text.Text
explain used written g1 g2 =
  "`" <> used <> "`: " <> counts g1 <> "; `" <> written <> "`: " <> counts g2
    <> (if bisimilar g1 g2 then "; the graphs are bisimilar but say different things about themselves (left undrawn, stopped at a bound): "
          <> Text.pack (show (signature g1)) <> " against " <> Text.pack (show (signature g2))
        else "; the graphs are not bisimilar")
  where
    counts g = Text.pack (show (length g.gStates)) <> " states, " <> Text.pack (show (length g.gTransitions)) <> " transitions"
