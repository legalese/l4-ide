{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE StrictData #-}

-- | @l4 explore@ against @l4 run@, over every short history of a small contract.
--
-- The graph that @l4 explore@ draws is a claim about what @l4 run@ would say of any history of acts and waits.
-- Each contract below is explored, its histories are run (as @l4 run@ runs a @#TRACE@: two or three events each in CI, two for most contracts; three events, or four of different events, in the full scope; for a few shapes histories of four events, and for two variants one of five), and the graph is held to what the run says.
-- The evaluator is the judge in every check below; no key is compared with a key.
-- It is read through the explorer's own reader of a breach ('blameOf', "L4.Lts.Marking"), and not through the text that @l4 run@ prints, so a fault in that reader moves both sides together (see what it does not see).
-- The one exception is named where it is: two contracts that are one, written two ways, must draw as many states and edges, and graphs that are bisimilar, whatever their counts, and a run prints the answer beside the counts ('twins'; a state is told by whether it is terminal, breached and by whom, an edge by its label, read as the walk reads it).
--
--   1. /Every run is in the graph./
--      For each history, the walk of the graph with the same labels exists: from the states the history without its last event can be in, there is an edge for that act (or a tick, for a wait).
--      A tick, or several, may stand for an act or a wait only where the run's log records a deadline missed at that event (a duty's own or a group's), because an act after a deadline is a tick and the act passed over; an act that the log does not record as matched may stay where it is.
--      The one tick that needs no missed deadline is the one that settles a provisional breach (legalese/l4-ide#1503): it may be taken where the event is at a later instant than the history was at.
--      A deadline that the run's log records as missed at an event must have some tick drawn from one of the states the history can be in, even one that leads back to a state that prints alike ("the run misses a deadline and the graph draws no tick"); not the tick of that deadline, and the tick that settles a breach does not count.
--      An act that the run's log records as matched to a duty, a permission or a prohibition must have an edge of its own.
--      Every prefix of a history is a history, so each step is checked, except the steps after one that has no state at all: those are not walked, and the table counts them.
--   2. /It ends in the right place./
--      The state reached says what @l4 run@ says of the history.
--      What a state says is what @l4 run@ says of the path that first reached it, run again here: the answer (fulfilled; breached, with who fails, in what order, over which duty and which deadline, and which failures decide it; or waiting, on which duties and joined how), with the instants left out, or, for the deadlines that a breach names, replaced by their place in the order of those deadlines, because the time abstraction may merge positions that differ only by a translation of time.
--      An act that violated a prohibition, as the print of a breach names it (its field as printed, digits included), must be the same act in the state. A lapse is printed with whatever act or wait came after it, and that is not held to the state.
--      The same act replayed on the path of the states the walk put the history in must give the history's own answer, in one of them at least, at the instant of the event, at its distance from the clock of that path, or at its distance from the last event that did something ("one state, two futures"); nothing is replayed when one of those paths is the history without its last event.
--      Every edge that is not the first path to its target is replayed as a history of its own, and its target must say what the run says of it ("an edge"), and for an act the run must take it (the act of an edge that the run passes over is a kind: for an edge that is the first path to its target too, held to the run's matching of the act, unless a deadline lapses at the same event); in CI only for the contracts that are not the generator's.
--   3. /Every state is a run./
--      The state's own claim (that it is breached, by which failures, deciding which; that it is fulfilled; the duties and connectives of a waiting position as the state prints them; the ledger cells it keeps) is the one @l4 run@ gives for the path that first reached it (for a ledger cell, the values the run wrote to it, not who wrote them).
--
-- A mismatch is a /kind/ (what differs), and is counted by how loudly the exploration says it left something undrawn: /loud/, when @l4 explore@ exits other than 0 on the contract ('coverageComplete': a refusal, an untried note, a state at a bound); /said/, when it exits 0 and its coverage line or a state names something it dropped, merged by name or did not read; /silent/, when it exits 0 and says nothing.
-- The clock bound that this test gives an exploration with a whole instant at a time (@eoUntil@) is not counted: a person running @l4 explore@ without @--until@ is told nothing of it.
-- The table ('goldenFile') counts each kind in those three classes, with the smallest contract that shows it in each.
-- It is pinned: a count that goes up, a kind that turns from loud or said to silent, or a kind that disappears without its row being taken out fails the test.
-- For each silent contract the table names a note, and a run prints its text: which fact the key leaves out and whether the evaluator hands it over, as read on the day the note was written.
-- A reviewer added each such fact to the key in a scratch copy (2026-12-28) for classes 1, 2 and 3 of #1457, and the findings of those kinds went in this test; no mend was built, and none was measured on the corpus.
-- The fifth shape of class 1 (a failure revealed by an act that a bare variable matched, which the step log never reads) was mended afterwards (legalese/l4-ide#1528); its contracts stay, and its row is gone from the table.
-- The same was done for #1489, under @--grid@, and was then built: the kinds that @armex@ and @armed@ showed are gone from the table (legalese/l4-ide#1489),
-- and so are the rows that three repeating contracts (@DO@, @MUST@ and @MAY repeats, OF THE ARMING@) gave under @--grid@, the "no step: waiting" one (3 histories) and the "one state, two futures" ones (3):
-- they were loud on those contracts, and the two explorations of @DO repeats, OF THE ARMING@ (by regions, and by grid, the only one the change reaches) draw 20 states between them where they drew 9 (2026-12-29).
-- A review of the first mend found a kind the table did not show, for want of a contract that has it: a duty that arms a later deadline, waiting beside another when the clock reaches it (@armpar@).
-- It is a subject now, it showed silent rows (1 and 4 histories) under the first mend, and it shows none under the key that holds when each such duty was armed.
-- A second review found the same under an @ONCE ALL HAVE@ barrier, whose members hand on a sentinel and not the barrier's @HENCE@.
-- It is held by section 18 of "LtsExploreSpec" and not by a subject here: a barrier member prints as @Sign Tenant@ in a state and as @Sign t@ in a run, and a party written as a constant prints expanded in an edge, so a subject with a barrier shows rows that say nothing about the key (tried on 2026-12-29).
--
-- The contracts are those of "SmallScopeSpec" (about a quarter of them in CI, chosen by a hash of the label, with every one that has an anchor, and in the full scope the singles and the pairs of its @Full@ scope that do not take a number, and not the triples of its @Nightly@ one; those that take a number are run by the generator's own coverage test and never explored, so nothing holds them to a graph; the table says how many CI leaves out) and beside them what that generator lacks and the explorer needs.
-- The shapes that the explorer once answered wrongly are in the CI half always, not by the luck of the sampling: #1165, #1167, #1168, #1169, #1192, #1217, #1288, #1358, #1375, #1377, #1383 and #1436, most of them cut down from the issues' own contracts (#1375's is a fixture's), with the keeping of cells that the issues' properties asked for, and the four kinds of #1457 (the issue's reader's contracts) with a fifth shape of its class 1 (its comment's).
-- Two variants of the contracts of #1457 (a pending side of a @ROR@ for class 2, a fold for class 3) show no mismatch in any history of three events or of four different events (four with a repeat are not run); in CI each is run on the one history of five events that shows it, and in the full scope on all the histories it has, which takes minutes each.
-- Beside them are a side of a @ROR@ lost inside a @RAND@, three parties, records as parties with a field that is computed, a bare and an owned @RECALL@ read by a guard, one rule used twice with its state in a ledger, the anchor @THE ARMING@ (also with a whole instant at a time), a rule that repeats and a contract that ends (@UNTIL@), which the explorer refuses aloud.
-- The anchors @THE JOIN@ and @THE DEADLINE@ are in no contract that CI runs; the scope line of the table counts the contracts of this run that have each anchor.
-- A repeating contract is explored with a bound (20 events and 200 states, to ask whether it closes) and the table says whether it closed; nothing asserts that it does, and one of them does not close today (legalese/l4-ide#1504).
--
-- /The full scope is run on a build host by hand before any change to "L4.Lts.Explore" or its key./
-- That is @L4_EXPLORE_RUN_SCOPE=full@, with the pinned table in its own file (@explore-against-run-full.txt@).
-- A run of it took 3,873 s on a 4-core Linux host (2026-12-29: 3,846 s of CPU), and the scope that held the run, the build included, peaked at 1.5 GB with a limit of 12 GiB; the live data at most was not measured in that run.
--
-- What it does not see:
--
--   * A history is two to four events long (one of five for two variants), over a few instants.
--     A fault that needs more events, or other instants, is not found, and nothing here says it is absent.
--   * A deadline that the run misses must have some tick in the graph, not its own: with two live deadlines, one of them can vanish from the graph while the other's tick satisfies the check.
--     The log names the duty that lapses (@dsNorm@ of an @Expired@ step) and each tick of the graph lists the duties it lapses (@eiWhose@), so the two can be compared; a trial of it (2026-12-29) found 17 histories in CI, on two contracts that the explorer already refuses aloud, where a duty in a side of an @ROR@ that is already lost lapses in the log and in no tick, because nothing in the graph waits for it.
--     Holding ticks to duties therefore needs a way to tell a lost side's lapse from a live one, which the log does not say; not written.
--   * A waiting state of a contract whose act is an input of the rule (@#1192@, the first of its twins) is not compared with the run's print of its position: the explorer prints the act that the input stands for and the run prints the input's name, so every such state would differ and a real difference would be lost among them.
--   * What a breached state prints as its position (which act broke a prohibition, what still waits behind the breach) is not compared with the run's print; its verdict is, and the act that violated a prohibition is.
--   * The bisimulation of the twins tells a state by who is blamed, not by which act the breach was of, so it cannot see @#1192@, which only the counts see; the ledgers of the two are not compared with each other.
--   * A waiting position is compared by the duties it prints (the modal, the act, who must act left out because a run prints a party it has not worked out by the name of its parameter) and by the connectives; not by the order or the brackets of the duties, nor by how much time is left.
--   * An edge is replayed as the path that first reached its source and then the edge's event, and not for an event earlier than that source's clock, or a tick that crosses no deadline on that path (the one that settles a breach excepted, which is replayed only when it is later than that clock) (the table counts them); the explorer visits a state again at an earlier clock, and the edge of that visit is not checked as its own.
--   * An edge carries the instant that first took it, and the walk checks labels and answers, not the instants at which an act is offered, except with a whole instant at a time, where an act's edge must end at the act's instant.
--   * What a state says is held to the run of the path that first reached it, and of the histories the walk puts into it, one act on; not to every path.
--   * The counts are histories (edges in the "an edge" rows, pairs of contracts in the twin rows), not faults: one fault can fill many rows of a kind, and two faults can share a row, and two changes of equal size in one row cancel out.
--   * The explorer's own bounds here are 10 events and 1500 states (6 and 150 for a rule that repeats); a contract that reaches one is counted loud, and what lies past it is not looked at.
--   * A graph that has more or fewer states than the same contract written out is a kind too (legalese/l4-ide#1383 and #1192): a key that says too much is wrong the other way.
--   * The breach of the run is read by the explorer's own reader ('blameOf'), and not from the text that @l4 run@ prints.
--     A fault in that reader makes the two sides agree more, and shows as a count that went down: read the contracts that a run prints, and the examples, before taking a row out.
--     Holding the reader to each form of the print (declared breaches, prohibitions, lapses) is not done.
--   * Who wrote a ledger line is not compared, and nor is any ledger cell that the key drops by design; a cell that the explorer keeps only the latest value of is compared by its latest value; the explorer's marks after a kept value (@ (dropped)@, @ (valid from ...)@) are removed before the comparison and not compared.
--   * The time that the test takes is not pinned: a slower evaluator or replay with the same graph changes nothing in the table.
--
-- To look closer at a contract:
-- @L4_EXPLORE_RUN_ONLY@ (a part of a label, or several joined by @|@) runs only those and does not compare with the pinned table;
-- @L4_EXPLORE_RUN_FAMILIES@ (@generator@, @lost side@, @shape@, @anchor@, @repeat@, @ending@, joined by @,@) selects by family;
-- @L4_EXPLORE_RUN_DEBUG@ (a label, with @L4_EXPLORE_RUN_DEBUG_MODE@ @regions@ or @grid 1@, and @L4_EXPLORE_RUN_DEBUG_FILE@) writes its states, edges and histories and the contract's source;
-- @L4_EXPLORE_RUN_PROGRESS@ (a file) appends a line for each contract with its seconds, states, histories, findings and histories that miss a deadline.
-- A run prints the examples, the contracts of each kind and the text of each note beneath the table, whether or not it fails.
module ExploreAgainstRunSpec (spec) where

import Control.Applicative ((<|>))
import Control.Exception (evaluate)
import Control.Monad (foldM, forM, when)
import Data.IORef (modifyIORef', newIORef, readIORef)
import Data.List (nub, sort, sortOn)
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe, isJust, isNothing, listToMaybe)
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.IO as Text
import System.CPUTime (getCPUTime)
import System.Directory (createDirectoryIfMissing, doesDirectoryExist, doesFileExist)
import System.Environment (lookupEnv)
import System.FilePath (takeDirectory)
import Text.Read (readMaybe)
import Test.Hspec

import L4.API.VirtualFS (checkWithImports, vfsFromList)
import L4.Evaluate.ValueLazy (NF (..), Value (..))
import L4.EvaluateLazy
  ( EvalConfig
  , EvalDirectiveResult (..)
  , EvalDirectiveValue (..)
  , ReductionOutcome (..)
  , execEvalModuleWithDeonticLog
  , execEvalModuleWithEnv
  , prettyEvalException
  , prettyLedger
  , resolveEvalConfig
  , skipLedgerDisplay
  )
import L4.EvaluateLazy.DeonticStep (DeonticStep (..), StepOutcome (Expired, JoinExpired, Matched))
import L4.Evaluate.ValueLazy (Environment)
import L4.Import.Resolution (ResolvedImport (..), TypeCheckWithDepsResult (..))
import L4.TypeCheck.Types (CheckResult (..))
import L4.Lts.Explore
import L4.Lts.Marking (Blame (..), BlameEntry (..), blameOf)
import L4.Lts.WhatIf (Rig (..))
import L4.Print (prettyLayout)
import L4.TracePolicy (cliDefaultPolicy)

import qualified ExploreAgainstRunShapes as Shapes
import GeneratorCoverageSpec (Case (..), action, fixedNow, header, party, render, selfMark, takesNumber, tshow)
import SmallScopeSpec (Block (..), Job (..), Profile (..), Scope (..), Sym (..), blocksOf, jobsOf, singlesAll)

-- ---------------------------------------------------------------------------
-- 1. What is enumerated

-- | An event of a history: an act (party, action as a @#TRACE@ writes it, instant)
-- or the clock moved.
data Event = EAct Text Text Int | EWait Int
  deriving stock (Eq, Ord, Show)

eventText :: Event -> Text
eventText = \ case
  EAct p a t -> "PARTY " <> p <> " DOES " <> a <> " AT " <> tshow t
  EWait t -> "WAITUNTIL " <> tshow t

eventAt :: Event -> Int
eventAt = \ case
  EAct _ _ t -> t
  EWait t -> t

-- | One contract and the histories it is held to.
data Subject = Subject
  { sLabel :: Text
  , sFamily :: Text
  , sSource :: Text
    -- ^ the module: the rule, and what it needs
  , sRule :: Text
  , sHistories :: [[Event]]
    -- ^ the longest histories; every prefix of one is a history too
  , sGrid :: Bool
    -- ^ also explored with a whole instant at a time, because it has an anchor
  , sRepeats :: Bool
    -- ^ the rule calls itself: its graph must close
  }

-- | Every list of up to @n@ events over these acts and a wait, each timed by
-- the first events of each vector.
historiesOf :: [(Text, Text)] -> Int -> [[Int]] -> [[Event]]
historiesOf acts n vectors =
  nub
    [ zipWith ev syms ts
    | k <- [1 .. n]
    , syms <- sequence (replicate k alphabet)
    , vec <- vectors
    , let ts = take k vec
    , length ts == k ]
  where
    alphabet = map Just acts <> [Nothing]
    ev (Just (p, a)) t = EAct p a t
    ev Nothing t = EWait t

-- | Every list of four different events (acts, and one wait), timed by each vector.
historiesInj :: [(Text, Text)] -> [[Int]] -> [[Event]]
historiesInj acts vectors =
  [ zipWith ev syms vec
  | syms <- pick (4 :: Int) alphabet
  , vec <- vectors ]
  where
    alphabet = map Just acts <> [Nothing]
    pick 0 _ = [[]]
    pick k xs = [ x : rest | (x, others) <- selects xs, rest <- pick (k - 1) others ]
    selects xs = [ (x, take i xs <> drop (i + 1) xs) | (i, x) <- zip [0 ..] xs ]
    ev (Just (p, a)) t = EAct p a t
    ev Nothing t = EWait t

-- | Whether a contract of the generator is in the CI sample: about a quarter of them, by a hash of the label, which does not
-- change when a contract is added to the lists or taken out of them, and every one with an anchor, which is explored a whole
-- instant at a time as well (there are few).
inSample :: Text -> Bool
inSample l = any (`Text.isInfixOf` l) ["THE ARMING", "THE JOIN", "THE DEADLINE"]
  || foldl' (\ h c -> (h * 31 + fromEnum c) `mod` 1000003) (7 :: Int) (Text.unpack l) `mod` 4 == 0

-- | The contracts of "SmallScopeSpec", with its lists and its instants.
nodeSubjects :: [Block] -> [Subject]
nodeSubjects blocks =
  [ Subject
      { sLabel = lbl
      , sFamily = "generator"
      , sSource = src
      , sRule = "c0"
      , sHistories = nub [ zipWith evOf j.jobSyms j.jobTimes | j <- js ]
      , sGrid = any (`Text.isInfixOf` src) ["THE ARMING", "THE JOIN", "THE DEADLINE"]
      , sRepeats = False }
  | b <- blocks
  , let jobsByLabel = Map.fromListWith (flip (<>)) [ (j.jobCase.label, [j]) | j <- jobsOf b ]
  , c <- b.blockCases
  , not (takesNumber c.root)
  , let lbl = c.label
        js = Map.findWithDefault [] lbl jobsByLabel
        src = Text.unlines (header <> ["GIVETH A DEONTIC Actor Action", "`c0` MEANS " <> Text.replace selfMark "`c0`" (render c.root), ""])
  , not (null js) ]
  where
    evOf = \ case
      SAct p a -> \ t -> EAct (party p) (action a) t
      STick -> EWait
      SWrong p -> \ t -> EAct (party p) "awrong" t

-- ---------------------------------------------------------------------------
-- 2. Contracts the generator of "SmallScopeSpec" lacks

lostHeader :: Text
lostHeader =
  Text.unlines
    [ "IMPORT prelude"
    , ""
    , "DECLARE Person IS ONE OF carol, dave, gus"
    , "DECLARE Coin IS ONE OF five, seven, nine"
    , "DECLARE Step IS ONE OF"
    , "  pay HAS amount IS A Coin"
    , "  stopA"
    , "  stopB"
    , "  go"
    , "  quit"
    , "  quit2"
    , "" ]

-- | The rule of one side: a failure kind (a declared breach after a @MAY@ or a
-- @MUST@, or a violated prohibition), over an act that is one of two, or a
-- shared one.
sideRule :: Text -> Maybe Text -> Text
sideRule modal shared =
  Text.unlines
    [ "GIVEN p IS A Person"
    , "      a IS A Step"
    , "GIVETH A DEONTIC Person Step"
    , "`side` MEANS " <> body
    , "" ]
  where
    prov = maybe "x EQUALS a" (\ s -> "x EQUALS a OR x EQUALS " <> s) shared
    body = case modal of
      "may-hence" -> "PARTY p MAY x PROVIDED " <> prov <> " WITHIN 2 HENCE BREACH BY p BECAUSE \"x\""
      "must-hence" -> "PARTY p MUST x PROVIDED " <> prov <> " WITHIN 2 HENCE BREACH BY p BECAUSE \"x\""
      _ -> "PARTY p SHANT x PROVIDED " <> prov <> " WITHIN 2"

sideD, sideE :: Text
sideD = "PARTY dave MAY quit WITHIN 2 HENCE BREACH BY dave BECAUSE \"y\""
sideE = "PARTY gus MAY quit WITHIN 2"

combine :: Text -> Text -> Text -> Text
combine comb s1 s2 = case comb of
  "flat" -> "       (" <> s1 <> ")\n  ROR  (" <> sideD <> ")\n  ROR  (" <> s2 <> ")\n"
  "two" -> "       (" <> s1 <> ")\n  ROR  (" <> s2 <> ")\n"
  "right" -> "       (" <> s1 <> ")\n  ROR  ((" <> sideD <> ") ROR (" <> s2 <> "))\n"
  _ -> "       ((" <> s1 <> ") RAND (" <> sideE <> "))\n  ROR  ((" <> s2 <> ") RAND (" <> sideE <> "))\n"

-- | (label, shared act, the two sides' acts, their parties, the acts of the histories)
actSets :: [(Text, Maybe Text, (Text, Text), (Text, Text), [(Text, Text)])]
actSets =
  [ ("unf-shared", Just "go", ("stopA", "stopB"), ("carol", "carol"), [("carol", "stopA"), ("carol", "stopB"), ("carol", "go"), ("dave", "quit")])
  , ("unf-disjoint", Nothing, ("stopA", "stopB"), ("carol", "carol"), [("carol", "stopA"), ("carol", "stopB"), ("dave", "quit")])
  , ("fld-shared", Just "pay nine", ("pay five", "pay seven"), ("carol", "carol"), [("carol", "pay OF five"), ("carol", "pay OF seven"), ("carol", "pay OF nine"), ("dave", "quit")])
  , ("fld-disjoint", Nothing, ("pay five", "pay seven"), ("carol", "carol"), [("carol", "pay OF five"), ("carol", "pay OF seven"), ("dave", "quit")])
  , ("fld-same", Nothing, ("pay five", "pay five"), ("carol", "carol"), [("carol", "pay OF five"), ("dave", "quit")])
  , ("two-parties", Just "go", ("stopA", "stopB"), ("carol", "gus"), [("carol", "stopA"), ("gus", "stopB"), ("carol", "go"), ("gus", "go"), ("dave", "quit")])
  ]

-- | The instants of the lost-side contracts: every window is 2, so a deadline
-- falls on 2: an act early, on it and after it, together and one by one.
lostVectors :: [[Int]]
lostVectors = [[0, 0, 0], [2, 2, 2], [1, 2, 3], [2, 3, 3], [0, 3, 3], [1, 1, 3]]

lostSubjects :: Bool -> [Subject]
lostSubjects full = plain <> shapes
  where
    maxLen = if full then 3 else 2
    plain =
      [ Subject
          { sLabel = modal <> "-" <> lbl <> "-" <> comb
          , sFamily = "lost side"
          , sSource = lostHeader <> sideRule modal shared <> "GIVETH A DEONTIC Person Step\n`gen` MEANS\n" <> combine comb ("`side` " <> p1 <> " (" <> a1 <> ")") ("`side` " <> p2 <> " (" <> a2 <> ")")
          , sRule = "gen"
          , sHistories = historiesOf acts maxLen lostVectors
          , sGrid = False
          , sRepeats = False }
      | modal <- modals, (lbl, shared, (a1, a2), (p1, p2), acts) <- actSets, comb <- if full then ["flat", "two", "right", "rand"] else ["flat", "rand"] ]
    -- one rule used on both sides of another ROR, one that returns to its own ROR through HENCE, one built by a fold
    -- the ones that repeat or are refused are alike: one of each is enough when the run is the short one
    ciKeep x = full || not (any (`Text.isSuffixOf` x.sLabel) ["-recur", "-fold"]) || "must-hence-fld-shared" `Text.isPrefixOf` x.sLabel
    shapes =
      filter ciKeep $ concat
        [ [ Subject (modal <> "-" <> lbl <> "-nested") "lost side" (base <> nested) "gen" (historiesOf acts maxLen lostVectors) False False
          , Subject (modal <> "-" <> lbl <> "-recur") "lost side" (base <> recur) "gen" (if full then historiesOf (take 3 (filter ((/= "dave") . fst) acts) <> [("dave", "quit")]) maxLen lostVectors else []) False True
          , Subject (modal <> "-" <> lbl <> "-fold") "lost side" (base <> fold') "gen" (historiesOf (filter ((/= "dave") . fst) acts <> [("dave", "quit"), ("gus", "quit")]) maxLen lostVectors) False False ]
        | modal <- modals
        , (lbl, shared, (a1, a2), (p1, p2), acts) <- actSets, lbl `elem` ["unf-shared", "fld-shared"]
        , let base = lostHeader <> sideRule modal shared
              nested = "GIVEN p IS A Person\n      a IS A Step\nGIVETH A DEONTIC Person Step\n`pair` MEANS\n       (`side` p a)\n  ROR  (" <> sideD <> ")\n\n"
                <> "GIVETH A DEONTIC Person Step\n`gen` MEANS\n       (`pair` " <> p1 <> " (" <> a1 <> "))\n  ROR  (`pair` " <> p2 <> " (" <> a2 <> "))\n"
              recur = "GIVEN p IS A Person\n      a IS A Step\nGIVETH A DEONTIC Person Step\n`round` MEANS\n       (`side` p a)\n  ROR  (PARTY dave MAY x PROVIDED x EQUALS quit OR x EQUALS quit2 WITHIN 2 HENCE `round` p a)\n\n"
                <> "GIVETH A DEONTIC Person Step\n`gen` MEANS `round` " <> p1 <> " (" <> a1 <> ")\n"
              fold' = "GIVEN m IS A PAIR OF Person, Step\nGIVETH A DEONTIC Person Step\n`one` MEANS\n  CONSIDER m\n  WHEN PAIR OF who, what THEN\n    IF who EQUALS dave\n    THEN " <> sideD <> "\n    ELSE `side` who what\n\n"
                <> "GIVETH A DEONTIC Person Step\n`gen` MEANS\n  foldr (GIVEN m, rest YIELD (`one` m) ROR rest)\n        (PARTY gus MAY quit WITHIN 2)\n        (LIST (PAIR OF " <> p1 <> ", " <> a1 <> "), (PAIR OF dave, quit), (PAIR OF " <> p2 <> ", " <> a2 <> "))\n" ]
    modals = if full then ["may-hence", "must-hence", "shant"] else ["must-hence", "shant"]

-- | The contracts of "ExploreAgainstRunShapes".
shapeSubjects :: Bool -> [Subject]
shapeSubjects full =
  [ Subject label "shape" src rule histories False (any (`Text.isInfixOf` label) ["comes round"])
  | (label, rule, acts, src) <- Shapes.shapes
  , let histories
          -- no history of three or four events shows a mismatch in these two, and each takes minutes in the full scope: in CI
          -- the one history of five events that shows each
          | not full, any (`Text.isInfixOf` label) ["a pending side", "built by a fold"] = extraHistories label
          | otherwise = historiesOf acts 3 (shapeVectors <> extraVectors label) <> (if full || (length acts <= 5 && needsFour label) then historiesInj acts fourVectors else [])
              <> extraHistories label ]
  where
    -- every way to put three events on the instants 0 to 3 in order: the issues' histories put two acts at one instant
    shapeVectors
      | full = [ [a, b, c] | a <- [0 .. 3], b <- [a .. 3], c <- [b .. 3] ]
      | otherwise = [[0, 0, 0], [0, 1, 1], [0, 2, 2], [0, 0, 3]]
    -- the instants a past shape needs that the lists above do not have: #1167's three events are all after
    -- the window of the first (2), so at 3 or later
    -- (#1375's duty lapses at 4 and the next window is at 5)
    extraVectors label
      | "#1167" `Text.isPrefixOf` label = [[3, 3, 3]]
      | "#1375" `Text.isPrefixOf` label = [[0, 1, 5], [0, 1, 6]]
      | otherwise = []
    -- the shape whose smallest history has four events and that has few acts (#1377's)
    needsFour label = "#1377" `Text.isPrefixOf` label
    -- a history that shows a shape of #1457 which the vectors above do not reach: one of four events at the instants
    -- the shape needs, and for two variants one of five (the full scope finds none shorter)
    extraHistories label
      | "a pending side" `Text.isInfixOf` label = [[EAct "dave" "sB" 0, EAct "carol" "a1" 0, EAct "carol" "a2" 0, EAct "dave" "go" 0, EAct "gus" "c" 0]]
      | "built by a fold" `Text.isInfixOf` label = [[EAct "carol" "start2" 0, EAct "carol" "lose1" 0, EAct "dave" "d" 1, EAct "carol" "go" 1, EAct "erin" "e" 1]]
      | "when the two duties lapse" `Text.isInfixOf` label = [[EAct "gus" "lenient" 0, EAct "carol" "a" 0, EAct "dave" "r" 0, EWait 3]]
      | "class 2: the same, on a side that is lost" `Text.isInfixOf` label = [[EAct "gus" "c" 0, EAct "gus" "lenient" 0, EAct "carol" "a" 0, EAct "dave" "r" 0]]
      | "class 4: a barrier of two members" `Text.isInfixOf` label = [[EAct "alice" "go" 0, EAct "bob" "stopB" 0, EAct "bob" "go" 1, EAct "erin" "quit" 1]]
      | otherwise = []
    -- four events
    fourVectors
      | full = [ [a, b, c, d] | a <- [0 .. 3], b <- [a .. 3], c <- [b .. 3], d <- [c .. 3] ]
      | otherwise = [[0, 0, 1, 1], [0, 1, 1, 1], [0, 1, 2, 3]]

-- | A contract with an anchor, a rule that repeats, and one that ends.
handSubjects :: [Subject]
handSubjects =
  [ Subject "armex: an anchor, entered at 0 or at 1" "anchor" armex "e" (historiesOf [("P", "z"), ("P", "x"), ("Q", "y")] 3 [[0, 1, 6], [1, 1, 6], [4, 6, 8], [0, 0, 5], [1, 2, 7]]) True False
  , Subject "armpar: an anchor, the duty that arms it entered at 0 or at 1, waiting beside another" "anchor" armpar "e" (historiesOf [("P", "z"), ("R", "w"), ("P", "x"), ("Q", "y")] 4 [[0, 1, 2, 6], [1, 1, 2, 6], [0, 1, 2, 5], [1, 1, 2, 5], [0, 0, 2, 7]]) True False
  , Subject "armed: an anchor, entered at 0 or at 4" "anchor" armed "d" (historiesOf [("P", "z"), ("P", "x"), ("Q", "y")] 3 [[4, 6, 14], [4, 6, 12], [0, 6, 12], [4, 5, 14]]) True False
  , Subject "lap: a rent that comes round" "repeat" lap "rent" (historiesOf [("Alice", "pay")] 3 [[0, 0, 0], [30, 30, 30], [10, 30, 31], [31, 31, 31]]) False True
  , Subject "owed: a rule under an UNTIL" "ending" owed "deal" (historiesOf [("Alice", "pay"), ("Bob", "stop")] 2 [[30, 36], [35, 36], [31, 36]]) False False
  ]
  where
    armex = Text.unlines
      [ "DECLARE Who IS ONE OF P, Q"
      , "DECLARE Step IS ONE OF x, y, z"
      , "GIVETH A DEONTIC Who Step"
      , "e MEANS"
      , "  PARTY P MAY z WITHIN 4"
      , "    HENCE (PARTY P MUST x WITHIN 0 OF 6 HENCE (PARTY Q MUST y WITHIN 5 OF THE ARMING))" ]
    armpar = Text.unlines
      [ "DECLARE Who IS ONE OF P, Q, R"
      , "DECLARE Step IS ONE OF x, y, z, w"
      , "GIVETH A DEONTIC Who Step"
      , "e MEANS"
      , "  (PARTY P MAY z WITHIN 4"
      , "    HENCE (PARTY P MUST x WITHIN 0 OF 8 HENCE (PARTY Q MUST y WITHIN 5 OF THE ARMING)))"
      , "  RAND (PARTY R MAY w WITHIN 4)" ]
    armed = Text.unlines
      [ "DECLARE Who IS ONE OF P, Q"
      , "DECLARE Step IS ONE OF x, y, z"
      , "GIVETH A DEONTIC Who Step"
      , "d MEANS (PARTY P MAY z WITHIN 4 HENCE (PARTY P MUST x WITHIN 6 HENCE (PARTY Q MUST y WITHIN 12 OF THE ARMING)))" ]
    lap = Text.unlines
      [ "DECLARE Who IS ONE OF Alice, Bob"
      , "DECLARE Step IS ONE OF pay, stop"
      , "GIVETH A DEONTIC Who Step"
      , "rent MEANS"
      , "    PARTY Alice"
      , "    MUST pay"
      , "    WITHIN 30"
      , "    HENCE rent"
      , "    LEST BREACH BY Alice" ]
    owed = Text.unlines
      [ "DECLARE Who IS ONE OF Alice, Bob"
      , "DECLARE Step IS ONE OF pay, stop"
      , ""
      , "GIVETH A DEONTIC Who Step"
      , "rent MEANS"
      , "    PARTY Alice"
      , "    MUST pay"
      , "    WITHIN 30"
      , "    HENCE rent"
      , "    LEST rent"
      , ""
      , "GIVETH A DEONTIC Who Step"
      , "deal MEANS"
      , "    UNTIL PARTY Bob DOES stop"
      , "        rent" ]

-- ---------------------------------------------------------------------------
-- 3. What the evaluator says

data Cls = CFulfilled | CBreached | CWaiting | CErrored
  deriving stock (Eq, Ord, Show)

-- | What @l4 run@ says of a history: its class, the printed answer with the
-- instants replaced by their order ('signature'), and, for a breach, which
-- failures it names and which decide it.
data Answer = Answer
  { anClass :: Cls
  , anSig :: Text
  , anVerdict :: Maybe BreachVerdict
  , anExpired :: Int
    -- ^ how many deadlines the run's log records as missed
  , anMatched :: Int
    -- ^ how many acts the run's log records as matched to a duty, a permission or a prohibition
  , anReveal :: [Text]
    -- ^ the acts with a field that the breach says showed its failures, as it prints them (no instants)
  }

-- | What a waiting position waits on: each obligation it prints (who, which of
-- @MUST@, @MAY@, @SHANT@ and @DO@, and the act), in order, and the connectives
-- that join them. How long is left, and how that is written (@WITHIN 1@ or
-- @WITHIN 0 OF 6@, for one duty), is left out: it is the evaluator's print and
-- not what the position waits on.
waitingSignature :: Text -> Text
waitingSignature t = Text.unwords (sort (obligations ws)) <> " | " <> Text.unwords [ w | w <- ws, w `elem` ["RAND", "ROR"] ]
  where
    ws = Text.words (Text.map (\ c -> if c == '(' || c == ')' then ' ' else c) t)
    stops = ["WITHIN", "HENCE", "LEST", "PROVIDED", "AFTER", "BEFORE", "RAND", "ROR", "OF", "NOTE:"]
    modals = ["MUST", "MAY", "SHANT", "DO"]
    -- who it waits on is left out: a party the run has not worked out is printed by the name of its parameter, and
    -- one it has by what it is, and the print says which, not the position; who must act shows in the acts a
    -- walk takes next
    named _ = "_" :: Text
    obligations = \ case
      ("PARTY" : rest) -> case break (`elem` modals) (take 12 rest) of
        (who, modal : _) ->
          let beyond = drop (length who + 1) rest
          in (named who <> " " <> modal <> " " <> Text.unwords (takeWhile (`notElem` stops) beyond)) : obligations beyond
        _ -> obligations rest
      (_ : rest) -> obligations rest
      [] -> []

-- | What a breach says, as the evaluator's own record of it and not as it is
-- printed (the print names the event that showed the lapse, which a wait does
-- as well as an act): the failures in the order it names them, each with who
-- failed, the duty missed or the reason given, and the place of its deadline
-- among the deadlines named; which of them decide it; whether it can still
-- grow. Two histories that differ by a translation of time say the same.
breachSignature :: BreachVerdict -> Text
breachSignature v =
  Text.intercalate "; " (zipWith failure [0 :: Int ..] v.bvFailures)
    <> " | decisive " <> tshow v.bvDecisive <> (if v.bvProvisional then " | provisional" else "")
  where
    deadlines = Set.fromList [ d | e <- v.bvFailures, Just d <- [e.beDeadline] ]
    failure i e =
      tshow i <> ": " <> maybe "nobody" id e.beParty <> " / " <> maybe "a declared breach" id e.beObliged
        <> maybe "" (\ r -> " because " <> r) e.beReason
        <> maybe "" (\ d -> " at deadline " <> tshow (Set.findIndex d deadlines)) e.beDeadline

answerOf :: EvalDirectiveResult -> [DeonticStep] -> Answer
answerOf res steps = withLedger (answerOf0 res steps)
  where
    -- what the run wrote in the ledgers, as its own print has it, without who wrote it or when
    withLedger a = a {anSig = a.anSig <> ledgerText}
    ledgerText =
      let ls = [ Text.stripEnd (fst (Text.breakOn "   " l)) | l <- Text.lines (foldMap prettyLedger res.shownLedger), not (Text.null (Text.strip l)) ]
      in if null ls then "" else "\n--- ledger:\n" <> Text.unlines ls

answerOf0 :: EvalDirectiveResult -> [DeonticStep] -> Answer
answerOf0 res steps = case res.result of
  Reduction (Reduced nf@(MkNF v)) ->
    let txt = prettyLayout nf
    in case v of
      ValBreached r ->
        let b = blameOf r
        in let verdict = MkBreachVerdict {bvFailures = b.blNamed, bvDecisive = b.blDecisive, bvProvisional = b.blProvisional} in Answer CBreached (breachSignature verdict) (Just verdict) expired matched (revealedBy txt)
      _ | Text.strip txt == "FULFILLED" -> Answer CFulfilled "FULFILLED" Nothing expired matched []
        | otherwise -> Answer CWaiting (waitingSignature txt) Nothing expired matched []
  Reduction (ReducedErrored e) -> Answer CErrored (Text.unlines (prettyEvalException e)) Nothing expired matched []
  other -> Answer CErrored (tshow other) Nothing expired matched []
  where
    -- a deadline missed: a duty's own, or a group's (@ONCE ALL HAVE WITHIN@), which lapses before the members' windows do
    expired = length [ () | s <- steps, lapse s.dsOutcome ]
    lapse = \ case
      Expired _ _ -> True
      JoinExpired _ _ -> True
      _ -> False
    matched = length [ () | s <- steps, Matched _ <- [s.dsOutcome] ]

-- | The heaps of the imports, as @l4 explore@ and @l4 run@ give them to the module: a
-- rule that calls the prelude finds it.
importEnvOf :: EvalConfig -> [ResolvedImport] -> IO Environment
importEnvOf cfg = foldM (\ env ri -> (env <>) . fst <$> execEvalModuleWithEnv cfg ri.riTypeChecked.entityInfo env ri.riTypeChecked.program) mempty

-- | The label the explorer gives an edge for an act, from the words of the trace: an act
-- with a field is @go OF ta@, and a party that is a record is @Who OF "R", 3@.
actLabel :: Text -> Text -> Text
actLabel p a = "PARTY " <> unparenParty p <> " DOES " <> unparenParty a

-- | A party or an action as the explorer writes it: @Who OF "R", 3@ for @(Who "R" 3)@.
-- The one the trace wraps in parentheses is written without them; a bare word stays.
unparenParty :: Text -> Text
unparenParty = ofDeep . unparen
  where
    unparen t = case Text.stripPrefix "(" t >>= Text.stripSuffix ")" of
      Just inner | balanced inner -> inner
      _ -> t
    balanced = (== Just 0) . foldl' (\ d c -> d >>= \ n -> let m = n + (if c == '(' then 1 else if c == ')' then -1 else 0 :: Int) in if m < 0 then Nothing else Just m) (Just 0) . Text.unpack

-- | 'ofForm' of a text and, in the same way, of each part of it in parentheses:
-- @Who (sum (range 1 30)) "Carol"@ as @Who OF (sum OF (range OF 1, 30)), "Carol"@.
ofDeep :: Text -> Text
ofDeep t = ofForm (Text.unwords (map deepWord (splitTop t)))
  where
    deepWord w = case Text.stripPrefix "(" w >>= Text.stripSuffix ")" of
      Just inner -> "(" <> ofDeep inner <> ")"
      Nothing -> w

-- | @go ta@ as @go OF ta@, and @Who "R" 3@ as @Who OF "R", 3@.
ofForm :: Text -> Text
ofForm t = case splitTop t of
  (_ : "OF" : _) -> t
  (w : rest@(_ : _)) -> w <> " OF " <> Text.intercalate ", " rest
  _ -> t

-- | The words of a text, a name in backticks, a text in quotes or a part in parentheses being one.
splitTop :: Text -> [Text]
splitTop = go [] "" Nothing (0 :: Int) . Text.unpack
  where
    flush cur acc = if null cur then acc else Text.pack (reverse cur) : acc
    go acc cur _ _ [] = reverse (flush cur acc)
    go acc cur q depth (c : cs) = case q of
      Just closer
        | c == closer -> go acc (c : cur) Nothing depth cs
        | otherwise -> go acc (c : cur) q depth cs
      Nothing
        | c == '`' || c == '"' -> go acc (c : cur) (Just c) depth cs
        | c == '(' -> go acc (c : cur) Nothing (depth + 1) cs
        | c == ')' -> go acc (c : cur) Nothing (depth - 1) cs
        | c == ' ' && depth == 0 -> go (flush cur acc) "" Nothing depth cs
        | otherwise -> go acc (c : cur) Nothing depth cs

-- | An edge's label with the one fixture's unevaluated field read as what it holds.
edgeText :: Text -> Text
edgeText = Text.replace "(0 PLUS 1)" "1"

-- | The acts that a breach, as it prints, names as having violated a prohibition: the line after each
-- @who did action@ whose block goes on to say @violated the prohibition@, as it is printed (the field of an
-- act is part of it, digits included, and the instant, which is on the lines between, is not). A lapse is
-- printed with the act or the wait that came after it, whichever it was, and that is not a fact of the
-- breach: two histories that reach one state differ in it by design.
revealedBy :: Text -> [Text]
revealedBy txt =
  sort [ l | (h, l, k) <- zip3 ls (drop 1 ls) (drop 4 ls), h == "who did action", "violated the prohibition" `Text.isPrefixOf` k ]
  where ls = map Text.strip (Text.lines txt)

-- | Run each list of events as @l4 run@ runs a @#TRACE@ of the rule from 0, a
-- module at a time (an empty list is a wait to 0).
runAll :: Text -> Text -> [[Text]] -> IO [Answer]
runAll src rule evss = concat <$> mapM chunk (chunksOf 300 evss)
  where
    chunksOf n xs = case splitAt n xs of
      (a, []) -> [a | not (null a)]
      (a, rest) -> a : chunksOf n rest
    chunk part = do
      cfg <- resolveEvalConfig (Just fixedNow) cliDefaultPolicy
      let directive evs =
            "#TRACE `" <> rule <> "` AT 0 WITH\n" <> Text.unlines [ "  " <> e | e <- if null evs then ["WAITUNTIL 0"] else evs ]
          full = src <> "\n" <> Text.unlines (map directive part)
      r <- case checkWithImports (vfsFromList []) full of
        Left errs -> fail ("a module of histories does not type-check: " <> show (take 3 errs) <> "\n" <> Text.unpack (Text.unlines (take 12 (Text.lines full))))
        Right r -> pure r
      env <- importEnvOf cfg r.tcdResolvedImports
      (_, results) <- execEvalModuleWithDeonticLog cfg r.tcdEntityInfo env r.tcdModule
      when (length results /= length part) $
        fail ("expected " <> show (length part) <> " answers, got " <> show (length results))
      -- worked out here, one chunk at a time: a lazy answer holds the run's whole log until the end of all the chunks,
      -- about 56 KB for each history, and a full scope ran out of memory on that
      let answers = [ answerOf res steps | (res, steps) <- results ]
      mapM_ evaluate answers
      pure answers

-- ---------------------------------------------------------------------------
-- 4. What the explorer draws

exploreSubject :: TimeScheme -> Maybe Rational -> (Int, Int) -> Subject -> IO (Either Text Graph)
exploreSubject time horizon (depth, cap) s = do
  -- as @l4 explore@ builds its rig: the ledger is not displayed, and the sites of the imports are read too
  cfg <- skipLedgerDisplay <$> resolveEvalConfig (Just fixedNow) cliDefaultPolicy
  r <- case checkWithImports (vfsFromList []) s.sSource of
    Left errs -> fail ("a contract does not type-check: " <> Text.unpack s.sLabel <> ": " <> show (take 3 errs))
    Right r -> pure r
  env <- importEnvOf cfg r.tcdResolvedImports
  let rig = MkRig {rigConfig = cfg, rigEntityInfo = r.tcdEntityInfo, rigEnv = env, rigModule = r.tcdModule}
      sites = keepCells (keptBy s.sLabel) (readSitesOf r.tcdModule [ ri.riTypeChecked.program | ri <- r.tcdResolvedImports ])
      opts = defaultExploreOptions {eoUntil = horizon, eoTime = time, eoMaxDepth = depth, eoMaxStates = cap}
  case startNamed r.tcdEntityInfo r.tcdModule s.sRule 0 of
    Left why -> pure (Left why)
    Right start -> explore opts sites rig start

-- | The cells that the properties of a past shape read, which @l4 explore@ keeps when it is given
-- the property (as @--keep@ does, @True@ for the whole history of a cell read by @RECALL ALL@, and
-- @False@ for its latest entry). Without them the cell is write-only, the explorer drops it, and
-- two positions that differ only in it are one state by design: the fault of #1165, #1167, #1169
-- and #1375 cannot show.
keptBy :: Text -> [(Text, Bool)]
keptBy label
  | "#1165" `Text.isPrefixOf` label = [("appointed", False)]
  | "#1167" `Text.isPrefixOf` label = [("x", False)]
  | "#1168" `Text.isPrefixOf` label = [("appointed", False)]
  | "a cell kept only as its latest value" `Text.isPrefixOf` label = [("appointed", False)]
  | "#1169" `Text.isPrefixOf` label = [("exact third", False)]
  | "#1375" `Text.isPrefixOf` label = [("closed", True)]
  -- #1383 was filed with no property given, so the command drops `closed` there and draws one state fewer in each
  -- of the pair (20 and 17, not 21 and 18); it is kept here so that the two draw the cell that the property reads (the ledgers of the
  -- two are not compared with each other)
  | "#1383" `Text.isPrefixOf` label = [("closed", True)]
  | otherwise = []

-- | What the exploration says of itself, which is what a reader of its answer is told.
-- 'Loud': @l4 explore@ exits other than 0 (a refusal, an untried note, a state bound
-- or a depth bound stopped it: 'coverageComplete'). 'Noted': exit 0, and nothing untried,
-- but its coverage line or a state names something it dropped, merged by name or did
-- not read (the count of acts passed over is not one: it does not say which). 'Silent': exit 0 and nothing said.
-- The clock bound of this test (@eoUntil@) is not counted: a person running @l4 explore@ with
-- no @--until@ is told nothing of it.
data Said = Loud | Noted | Silent
  deriving stock (Eq, Ord, Show)

saidOf :: Graph -> Said
saidOf g
  | not (coverageComplete g.gCoverage) = Loud
  | any (not . null . (.snUnread)) g.gStates
      || not (null g.gCoverage.cvDropped)
      || not (null g.gCoverage.cvMergedByName)
      || g.gCoverage.cvUnspellable > 0
      || not (null g.gCoverage.cvAnswersByForm) = Noted
  | otherwise = Silent

-- ---------------------------------------------------------------------------
-- 5. The three checks

-- | One thing the graph gets wrong.
data Finding = Finding
  { fKind :: Text
  , fHistory :: [Text]
  , fDetail :: Text
  }

data Result = Result
  { rLabel :: Text
  , rMode :: Text
  , rRefused :: Maybe Text
  , rSaid :: Said
  , rStates :: Int
  , rNodes :: Int
  , rWalked :: Int
  , rErrored :: Int
  , rFindings :: [Finding]
  , rVerdicts :: Map.Map Cls Int
  , rMissed :: Int
  , rLate :: Int
  , rTied :: Int
  , rClosed :: Maybe Bool
  , rSize :: Int
  , rSkipped :: Int
  , rEdges :: Int
  , rEdgesReplayed :: Int
  , rEdgesRefused :: Int
  , rEdgesBySibling :: Int
  , rEdgesSkipped :: Int
  , rWaitingCompared :: Int
    -- ^ the waiting states whose own print was compared with the run's
  , rCellsCompared :: Int
    -- ^ the ledger cells that states keep and that were compared with the run's
  , rShape :: Maybe Shape
    -- ^ what the graph is, as far as a bisimulation sees it (the twins are held to each other by it); only a compact copy, because a graph holds a position in each state
  }

-- | Where the ledger begins in an answer's signature.
ledgerMark :: Text
ledgerMark = "\n--- ledger:\n"

-- | A line of the printed ledger that is a cell: its path and what follows @ IS @, with the line's own spacing kept
-- (the first word of the line is dropped: who wrote it, and when, is not compared).
ledgerCellLine :: Text -> Maybe (Text, Text)
ledgerCellLine l
  | Text.isPrefixOf "  " l =
      let (path, rest) = Text.breakOn " IS " (Text.drop 1 (snd (Text.breakOn " " (Text.stripStart l))))
      in if Text.null rest then Nothing else Just (Text.strip path, Text.drop 4 rest)
  | otherwise = Nothing

-- | Which ledger a line of the printed ledger heads, when it is a heading.
ledgerHeading :: Text -> Maybe Text
ledgerHeading l
  | l == "Official record:" = Just "OFFICIAL"
  | Just who <- Text.stripPrefix "Ledger (" l >>= Text.stripSuffix "):" = Just who
  | l == "Ledger:" = Just ""
  | Text.isPrefixOf "  " l = Nothing
  | otherwise = Just "-"

-- | The values the run wrote to a cell of a ledger (@OFFICIAL@, or a party's own), in order, as the signature of the answer has them:
-- the lines of the printed ledger, without who wrote them or when.
ledgerValuesOf :: Text -> Text -> Text -> [Text]
ledgerValuesOf ledger cell sig = go "" (Text.lines (snd (Text.breakOn ledgerMark sig)))
  where
    plain = Text.filter (/= '`')
    go _ [] = []
    go cur (l : ls) = case (ledgerCellLine l, ledgerHeading l) of
      (Just (path, value), _) -> [ value | cur == ledger, plain path == plain cell ] <> go cur ls
      (_, Just who) -> go who ls
      _ -> go cur ls

-- | The answer with each cell that the explorer keeps only the latest value of (@--keep-latest@) reduced, in the ledger the run printed, to
-- its latest value: the older ones are dropped by the asking, and a state that does not hold them is not wrong.
latestOnly :: [Text] -> Answer -> Answer
latestOnly cells a
  | null cells || Text.null rest = a
  | otherwise = a {anSig = pre <> ledgerMark <> Text.unlines [ l | (i, l) <- zip [0 :: Int ..] body, i `Set.member` kept ]}
  where
    plain = Text.filter (/= '`')
    (pre, rest) = Text.breakOn ledgerMark a.anSig
    body = Text.lines (Text.drop (Text.length ledgerMark) rest)
    -- each line with the cell it writes, when that is one of the latest-only cells
    tagged = go "" (zip [0 :: Int ..] body)
      where
        go _ [] = []
        go cur ((i, l) : ls) = case (ledgerCellLine l, ledgerHeading l) of
          (Just (path, _), _) -> (i, if plain path `elem` map plain cells then Just (cur, plain path) else Nothing) : go cur ls
          (_, Just who) -> (i, Nothing) : go who ls
          _ -> (i, Nothing) : go cur ls
    lastOf = Map.fromList [ (k, i) | (i, Just k) <- tagged ]
    kept = Set.fromList [ i | (i, mk) <- tagged, maybe True (\ k -> Map.lookup k lastOf == Just i) mk ]

-- | A kept cell holds what the run wrote: all of it, or its latest value, as the run wrote it. The explorer adds two marks of its own
-- after a value (@ (dropped)@, and @ (valid from ...)@ on a rule that is scoped in time), and nothing else is added to it.
ledgerAgrees :: Keep -> [Text] -> [Text] -> Bool
ledgerAgrees keep kept wrote = case keep of
  KeptAll -> map stripMarks kept == wrote
  KeptLatest -> case (kept, reverse wrote) of
    ([k], w : _) -> stripMarks k == w
    ([], []) -> True
    _ -> False
  where
    stripMarks t0 = dropValid (dropSuffix " (dropped)" t0)
    dropSuffix suffix t = fromMaybe t (Text.stripSuffix suffix t)
    dropValid t = case Text.breakOnEnd " (valid from " t of
      (upTo, rest) | not (Text.null upTo), ")" `Text.isSuffixOf` rest -> Text.dropEnd (Text.length " (valid from ") upTo
      _ -> t

-- | Work out all that a 'Result' keeps. A finding is a thunk that reads the graph, the answers and the walk it comes from,
-- and nothing reads it until the table is written, so without this each graph with a finding stays in memory to the end.
settle :: Result -> IO ()
settle r = do
  _ <- evaluate (sum [ Text.length f.fKind + Text.length f.fDetail + sum (map Text.length f.fHistory) | f <- r.rFindings ])
  _ <- evaluate (sum (Map.elems r.rVerdicts))
  -- the closing check of a rule that repeats holds the whole graph it explored until it is read
  _ <- evaluate (r.rClosed == Just True)
  pure ()

-- | The start state, each state as the table of 'bisimilarShapes' tells it (terminal, breached, by whom), and each edge (from, label, to).
data Shape = Shape Int [(Int, (Bool, Bool, [Text]))] [(Int, Text, Int)]
  deriving stock (Eq, Show)

shapeOf :: Graph -> Shape
shapeOf g =
  Shape (case [ s.snId | s <- g.gStates, s.snDepth == 0 ] of { (i : _) -> i; [] -> 0 })
    [ (s.snId, (s.snTerminal, isJust s.snBlame, sort (fromMaybe [] s.snBlame))) | s <- g.gStates ]
    [ (t.tnFrom, edgeText t.tnLabel, t.tnTo) | t <- g.gTransitions ]

-- | Strong bisimilarity of the start states of two graphs: a state is told by whether it is terminal, breached and by whom; an edge by its label.
-- (The algorithm of the rule-use test family, which compares a rule used twice with the obligations written out.)
bisimilarShapes :: Shape -> Shape -> Bool
bisimilarShapes (Shape start1 st1 ed1) (Shape start2 st2 ed2) = final Map.! (1 :: Int, start1) == final Map.! (2, start2)
  where
    nodes = [ (1, i) | (i, _) <- st1 ] <> [ (2, i) | (i, _) <- st2 ]
    label = Map.fromList ([ ((1, i), l) | (i, l) <- st1 ] <> [ ((2, i), l) | (i, l) <- st2 ])
    out = Map.fromListWith (<>) ([ ((1, f), [(l, (1, t))]) | (f, l, t) <- ed1 ] <> [ ((2, f), [(l, (2, t))]) | (f, l, t) <- ed2 ])
    final = refine (number [ (n, label Map.! n) | n <- nodes ])
    refine blocks =
      let sigs = [ (n, (blocks Map.! n, Set.fromList [ (l, blocks Map.! t) | (l, t) <- Map.findWithDefault [] n out ])) | n <- nodes ]
          next = number sigs
      in if Set.size (Set.fromList (Map.elems next)) == Set.size (Set.fromList (Map.elems blocks)) then next else refine next
    number xs =
      let ids = Map.fromList (zip (Set.toList (Set.fromList (map snd xs))) [0 :: Int ..])
      in Map.fromList [ (n, ids Map.! k) | (n, k) <- xs ]

emptyResult :: Subject -> Text -> Result
emptyResult s modeName = (emptyResultNamed s.sLabel modeName) {rSize = Text.length s.sSource}

emptyResultNamed :: Text -> Text -> Result
emptyResultNamed lbl modeName = Result lbl modeName Nothing Silent 0 0 0 0 [] Map.empty 0 0 0 Nothing 0 0 0 0 0 0 0 0 0 Nothing

className :: Cls -> Text
className = \ case
  CFulfilled -> "fulfilled"
  CBreached -> "breached"
  CWaiting -> "waiting"
  CErrored -> "error"

checkSubject :: Bool -> Text -> TimeScheme -> Subject -> IO Result
checkSubject edgesToo modeName time s
  | null s.sHistories = do
      -- a contract that repeats and is not walked: only whether its graph closes
      dumpLabel <- lookupEnv "L4_EXPLORE_RUN_DEBUG"
      dumpFile <- lookupEnv "L4_EXPLORE_RUN_DEBUG_FILE"
      when (dumpLabel == Just (Text.unpack s.sLabel)) (maybe (pure ()) (\ f -> Text.writeFile (f <> ".l4") s.sSource) dumpFile)
      eg <- exploreSubject Regions Nothing (20, 200) s
      pure ((emptyResult s modeName) {rClosed = Just (either (const False) (null . (.cvStops) . (.gCoverage)) eg), rStates = either (const 0) (length . (.gStates)) eg})
  | otherwise = do
  let maxAt = maximum (0 : [ eventAt e | h <- s.sHistories, e <- h ])
      -- regions are explored as @l4 explore@ does by default, with no clock bound; a whole instant at a time
      -- needs one (@--grid N@ with @--until@)
      horizon = case time of
        Regions -> Nothing
        Grid _ -> Just (fromIntegral (maxAt + 1))
  tA <- getCPUTime
  eg <- exploreSubject time horizon (if s.sRepeats then (6, 150) else (10, 1500)) s
  tB <- getCPUTime
  lapFile <- lookupEnv "L4_EXPLORE_RUN_TIMES"
  maybe (pure ()) (\ f -> appendFile f (Text.unpack s.sLabel <> " explore " <> show (fromIntegral (tB - tA) / (1e12 :: Double)) <> "\n")) lapFile
  case eg of
    Left why -> pure ((emptyResult s modeName) {rRefused = Just (Text.take 200 why), rSaid = Loud})
    Right g -> do
      let states = g.gStates
          nodes = sortOn length (nub [ take k h | h <- s.sHistories, k <- [0 .. length h] ])
          tracesOf = map (map eventText)
      -- a path that two checks both ask for is run once
      memo <- newIORef Map.empty
      let runMemo paths = do
            known <- readIORef memo
            let new = nub [ p | p <- paths, not (Map.member p known) ]
            answers' <- map (latestOnly [ c | (c, False) <- keptBy s.sLabel ]) <$> runAll s.sSource s.sRule new
            modifyIORef' memo (\ m -> foldr (uncurry Map.insert) m (zip new answers'))
            known' <- readIORef memo
            pure [ a | p <- paths, Just a <- [Map.lookup p known'] ]
      -- every state is run along the path that first reached it, and every history is run
      stateAns <- runMemo (map (.snEvents) states)
      tC <- getCPUTime
      nodeAns <- runMemo (tracesOf nodes)
      tD <- getCPUTime
      maybe (pure ()) (\ f -> appendFile f ("  states " <> show (fromIntegral (tC - tB) / (1e12 :: Double)) <> " nodes " <> show (fromIntegral (tD - tC) / (1e12 :: Double)) <> "\n")) lapFile
      let stateAnswer = Map.fromList (zip (map (.snId) states) stateAns)
          nodeAnswer = Map.fromList (zip nodes nodeAns)
          said = saidOf g
          outs = Map.fromListWith (<>) [ (t.tnFrom, [t]) | t <- g.gTransitions, t.tnKind /= EdgeTerminal ]
          ticksFrom i = [ t.tnTo | t <- Map.findWithDefault [] i outs, t.tnKind == EdgeTick ]
          -- the ticks that can stand for a deadline: the one that settles a breach is no deadline's
          deadlineTicksFrom i = [ t.tnTo | t <- Map.findWithDefault [] i outs, t.tnKind == EdgeTick, not (isSettleTickLabel t.tnLabel) ]
          tickClosure is = go (Set.fromList is) is
            where
              go seen [] = Set.toList seen
              go seen (x : xs) =
                let new = [ y | y <- ticksFrom x, not (Set.member y seen) ]
                in go (foldr Set.insert seen new) (new <> xs)
          actsFrom lbl i = [ t.tnTo | t <- Map.findWithDefault [] i outs, t.tnKind == EdgeAct, edgeText t.tnLabel == edgeText lbl ]
          start = case [ st.snId | st <- states, st.snDepth == 0 ] of
            (i : _) -> i
            [] -> 0
          stateById0 = Map.fromList [ (st.snId, st) | st <- states ]
          sigOf i = maybe "" (.anSig) (Map.lookup i stateAnswer)
          clsOf i = maybe CErrored (.anClass) (Map.lookup i stateAnswer)
          revealOf i = maybe [] (.anReveal) (Map.lookup i stateAnswer)
          expiredOf0 h' = maybe 0 (.anExpired) (Map.lookup h' nodeAnswer)
          matchedOf h' = maybe 0 (.anMatched) (Map.lookup h' nodeAnswer)
          -- walk the nodes, shortest first: a node's candidates are the states a walk of its history can end in
          step (cands, found) h = case h of
            [] -> (Map.insert [] [start] cands, found)
            _ -> case (Map.lookup (init h) cands, Map.lookup h nodeAnswer) of
              (Just parents, Just ans) | ans.anClass /= CErrored ->
                let e = last h
                    -- a tick is a deadline passing: the walk may take one only when the run's log records a deadline
                    -- missed at this event
                    crossed = expiredOf0 h > expiredOf0 (init h)
                    -- a breach that may still grow is settled by the clock leaving its instant, which no deadline need
                    -- cross: the graph draws that tick from the state (legalese/l4-ide#1503), and the walk takes it
                    -- when the event is at a later instant than the history was at
                    settled = if eventAt e > clockOfHistory (init h)
                      then [ t.tnTo | p <- parents, t <- Map.findWithDefault [] p outs, t.tnKind == EdgeTick, isSettleTickLabel t.tnLabel ]
                      else []
                    reached = nub (parents <> settled)
                    tc = if crossed then tickClosure reached else reached
                    -- with a whole instant at a time the clock is part of a state: an act's edge ends at the act's own
                    -- instant, and no state the walk is in stands later than the event
                    gridded = case time of
                      Grid _ -> True
                      Regions -> False
                    clockIs i = maybe 0 (floor . (.snClock)) (Map.lookup i stateById0)
                    moves = case e of
                      EAct p a t -> [ j | j <- concatMap (actsFrom (actLabel p a)) tc, not gridded || clockIs j == t ]
                      EWait _ -> []
                    -- an act the run's log records as matched to a duty, a permission or a prohibition must have an
                    -- edge; an act it passes over (a deadline gone, or nothing to match) is a tick, or stays
                    matchedNow = isAct e && matchedOf h > matchedOf (init h)
                    pool = [ i | i <- nub (if matchedNow then moves else tc <> moves), not gridded || clockIs i <= eventAt e ]
                    okSig = [ i | i <- pool, sigOf i == ans.anSig ]
                    -- an act (with a field, or another act altogether), taken in time, that showed the breach: the state must say the same act
                    checkReveal = matchedNow && not (null ans.anReveal) && expiredOf0 h == expiredOf0 (init h)
                    ok = if checkReveal then [ i | i <- okSig, revealOf i == ans.anReveal ] else okSig
                    -- a deadline missed at this event is a tick of the graph, from a state the history can be in
                    noTick = [ Finding "the run misses a deadline and the graph draws no tick" (map eventText h) (render1 ans) | crossed, all (null . deadlineTicksFrom) parents ]
                in if not (null ok)
                     then (Map.insert h ok cands, found <> noTick)
                     else if not (null okSig)
                       then (cands, found <> [Finding "the breach is the same, shown by an act with another field" (map eventText h) (render1 ans <> "\n--- shown by: " <> Text.intercalate "; " ans.anReveal <> "\n--- the graph:\n" <> Text.intercalate "\n--- or:\n" [ sigOf i <> "\n--- shown by: " <> Text.intercalate "; " (revealOf i) | i <- okSig ])])
                       else (cands, found <> [kindOf h e ans tc moves pool])
              _ -> (cands, found)
          kindOf h e ans tc moves pool
            | null moves && isAct e && not (any (\ i -> clsOf i == ans.anClass) pool) =
                Finding ("no step: the run is " <> className ans.anClass) (map eventText h) (render1 ans)
            | otherwise =
                let near = case moves of
                      (i : _) -> i
                      [] -> case tc of
                        (i : _) -> i
                        [] -> start
                    sc = clsOf near
                    kind
                      | sc /= ans.anClass = "the run is " <> className ans.anClass <> ", the state is " <> className sc
                      | ans.anClass == CBreached && finalOnly = "the breach is the same, final in the run and provisional in the state"
                      | ans.anClass == CBreached = "the breach differs in who fails, in what order, over which duty or deadline, or who decides"
                      | otherwise = "what it waits on, or what the ledgers hold, differs"
                    -- the same breach with only the word "provisional" more, in any state the walk could be in
                    finalOnly = any (\ i -> clsOf i == CBreached && Text.replace " | provisional" "" (sigOf i) == ans.anSig) (near : pool)
                    -- an act that no edge of the graph offers, and that the run takes all the same
                    unoffered = if null moves && isAct e then ", after an act no edge offers" else ""
                in Finding (kind <> unoffered) (map eventText h) (render1 ans <> "\n--- the graph:\n" <> sigOf near)
          render1 ans = ans.anSig
          isAct = \ case EAct {} -> True; EWait _ -> False
          (candsAll, findings1) = foldl' step (Map.empty, []) nodes
          -- check 3: what each state says against what @l4 run@ says of the path to it
          claims =
            [ Finding kind (st.snEvents) detail
            | st <- states
            , Just ans <- [Map.lookup st.snId stateAnswer]
            , let claimedFulfilled = Text.strip st.snResidual == "FULFILLED"
            , (kind, detail) <- case (ans.anClass, st.snVerdict) of
                (CBreached, Just v) | Just v == ans.anVerdict -> []
                                   | otherwise -> [("the state's claim: the breach differs from its run", Text.pack (show v) <> "\n" <> Text.pack (show ans.anVerdict))]
                (CBreached, Nothing) -> [("the state's claim: not breached, and its run is", st.snResidual)]
                (c, Just _) | c /= CBreached -> [("the state's claim: breached, and its run is " <> className c, st.snResidual)]
                (CFulfilled, _) | not claimedFulfilled -> [("the state's claim: not fulfilled, and its run is", st.snResidual)]
                (c, _) | claimedFulfilled && c /= CFulfilled -> [("the state's claim: fulfilled, and its run is " <> className c, st.snResidual)]
                (CWaiting, _) | not (inputActContract s.sLabel), waitingSignature st.snResidual /= fst (Text.breakOn ledgerMark ans.anSig) ->
                  [("the state's claim: what it waits on differs from its run", waitingSignature st.snResidual <> "\n--- its run:\n" <> fst (Text.breakOn ledgerMark ans.anSig))]
                _ -> []
            -- and the cells of the ledgers that the state keeps are the ones the run wrote, as it wrote them
            ++ [ ("the state's claim: a ledger cell differs from its run", cell.lcLedger <> ": " <> cell.lcCell <> ": the state keeps " <> tshow cell.lcValues <> " (" <> tshow cell.lcKeep <> "), the run wrote " <> tshow got)
               | cell <- st.snLedger
               , let got = ledgerValuesOf cell.lcLedger cell.lcCell ans.anSig
               , not (ledgerAgrees cell.lcKeep cell.lcValues got) ] ]
          -- check 2, the future: the same act on the path that first reached the state the walk put the history in must
          -- give the answer the history's own run gives, at the same instant, or at the same distance from the clock
          -- (the explorer chooses which instants stand for a region, so either may be the one it tried)
          clockOfHistory h = case h of
            [] -> 0
            _ -> eventAt (last h)
          clockOfState i = maybe 0 (floor . (.snClock)) (Map.lookup i stateById)
          -- the instant of the last event of a history that the run matched or that missed a deadline: an act the run passes
          -- over only moves the clock, and the same act is then offered at the same distance from the last event that did
          -- something
          meaningfulClock h' = last (0 : [ eventAt ev | k <- [1 .. length h'], let ev = h' !! (k - 1), matchedOf (take k h') > matchedOf (take (k - 1) h') || expiredOf0 (take k h') > expiredOf0 (take (k - 1) h') ])
          stateById = Map.fromList [ (st.snId, st) | st <- states ]
          retime e t = case e of
            EAct p a _ -> EAct p a t
            EWait _ -> EWait t
          -- for a history, the replays of its last event on the paths of the candidates of its parent, none when one of those
          -- paths is the parent itself (the replay is then the history)
          replaysOf h = case (h, Map.lookup (init h) candsAll) of
            (_ : _, Just ps)
              | Map.member h candsAll
              , not (any (\ i -> maybe False ((== map eventText (init h)) . (.snEvents)) (Map.lookup i stateById)) ps) ->
                  [ (i, st.snEvents <> [eventText (retime e t)])
                  | i <- ps, Just st <- [Map.lookup i stateById]
                  , t <- nub [eventAt e, eventAt e - clockOfHistory (init h) + clockOfState i, eventAt e - meaningfulClock (init h) + clockOfState i]
                  , t >= clockOfState i ]
              where e = last h
            _ -> []
          requests = nub (concat [ replaysOf h | h <- nodes ])
      tE <- getCPUTime
      replayAnswers <- runMemo (map snd requests)
      tF <- getCPUTime
      -- check 3, the edges: a walk the graph draws is a run. Each edge that is not the first path to its target is
      -- run, as the path of its source and then its event, and held to the answer of the target
      let edgeEvent ev = Text.unwords (Text.words (prettyLayout ev))
          instantOfEvent t = case reverse (Text.words t) of
            (w : _) -> (readMaybe (Text.unpack w) :: Maybe Integer)
            [] -> Nothing
          isTickLabel l = "time passes" `Text.isPrefixOf` l || isSettleTickLabel l
          edgeCandidates =
            [ (key, fromSt, fromSt.snEvents <> [edgeEvent ev])
            | edgesToo
            , (key@(f, _, t), ev) <- Map.toList g.gEdgeEvents
            , Just fromSt <- [Map.lookup f stateById]
            , Just toSt <- [Map.lookup t stateById]
            , fromSt.snEvents <> [edgeEvent ev] /= toSt.snEvents ]
          -- an edge is drawn from the visit of its source that first took it, and a state is visited again at an
          -- earlier clock: an event earlier than the clock of the path that first reached the source is not a history
          -- that path can be followed by
          -- the tick that settles a breach is a history only after the source's clock: a state is visited at more than
          -- one clock and each visit draws its own, so one of them can be at the clock of the first path, where it
          -- settles nothing
          laterThan l = if isSettleTickLabel l then (>) else (>=)
          edgeRequests = [ (key, fromSt, path) | (key@(_, l, _), fromSt, path) <- edgeCandidates
                         , maybe True (\ i -> laterThan l (fromIntegral i) fromSt.snClock) (instantOfEvent (last path)) ]
          edgePaths = nub [ path | (_, _, path) <- edgeRequests ]
          targetsOf = Map.fromListWith (<>) [ ((f, l), [t]) | (f, l, t) <- Map.keys g.gEdgeEvents ]
      edgePathAnswers <- runMemo edgePaths
      tG <- getCPUTime
      maybe (pure ()) (\ f -> appendFile f ("  walk " <> show (fromIntegral (tE - tD) / (1e12 :: Double)) <> " replays " <> show (fromIntegral (tF - tE) / (1e12 :: Double)) <> " " <> show (length requests) <> " edges " <> show (fromIntegral (tG - tF) / (1e12 :: Double)) <> " " <> show (length edgePaths) <> "\n")) lapFile
      let edgeAnswer = Map.fromList (zip edgePaths edgePathAnswers)
          edgeRefused = length [ () | (_, _, path) <- edgeRequests, Just ra <- [Map.lookup path edgeAnswer], ra.anClass == CErrored ]
          -- a tick is a history of the graph only if the event crosses a deadline on this path, or settles a breach (legalese/l4-ide#1503)
          edgeReplayed =
            [ (key, path, ra, fromAns)
            | (key@(f, l, _), _, path) <- edgeRequests
            , Just ra <- [Map.lookup path edgeAnswer]
            , ra.anClass /= CErrored
            , Just fromAns <- [Map.lookup f stateAnswer]
            , not (isTickLabel l) || isSettleTickLabel l || ra.anExpired > fromAns.anExpired ]
          -- an edge whose own target is not what the run says
          edgeWrong =
            [ (path, ra, ta, kind, passesBySibling)
            | ((f, l, t), path, ra, fromAns) <- edgeReplayed
            , Just ta <- [Map.lookup t stateAnswer]
            , Just kind <- [edgeKind (isTickLabel l) fromAns path ra ta]
            -- one label can lead to several states, each for a visit of the source: the replay may be the answer of another
            , let siblings = [ a | t' <- Map.findWithDefault [] (f, l) targetsOf, t' /= t, Just a <- [Map.lookup t' stateAnswer] ]
            , let passesBySibling = any (\ a -> isNothing (edgeKind (isTickLabel l) fromAns path ra a)) siblings ]
          -- an act edge that is the first path to its target is not replayed, and the run of its target is the run of that path: the act must
          -- be one that the run takes, not one it passes over
          firstPathPassed =
            [ Finding "an edge: the graph offers an act that the run passes over" toSt.snEvents (render1 ta)
            | edgesToo
            , ((f, l, t), ev) <- Map.toList g.gEdgeEvents
            , not (isTickLabel l)
            , Just fromSt <- [Map.lookup f stateById]
            , Just toSt <- [Map.lookup t stateById]
            , fromSt.snEvents <> [edgeEvent ev] == toSt.snEvents
            , Just fromAns <- [Map.lookup f stateAnswer]
            , Just ta <- [Map.lookup t stateAnswer]
            , ta.anClass /= CErrored
            , ta.anMatched <= fromAns.anMatched
            , ta.anExpired == fromAns.anExpired ]
          edgeFindings = firstPathPassed <> [ Finding ("an edge: " <> kind) path (render1 ra <> "\n--- the state it leads to:\n" <> ta.anSig) | (path, ra, ta, kind, False) <- edgeWrong ]
          edgeBySibling = length [ () | (_, _, _, _, True) <- edgeWrong ]
          edgeKind isTick fromAns path ra ta
            | ra.anSig /= ta.anSig = Just $
                if ra.anClass /= ta.anClass then "the run is " <> className ra.anClass <> ", the state is " <> className ta.anClass
                else if ra.anClass == CBreached && Text.replace " | provisional" "" ta.anSig == ra.anSig then "the breach is the same, final in the run and provisional in the state"
                else if ra.anClass == CBreached then "the breach differs in who fails, in what order, over which duty or deadline, or who decides"
                else "what it waits on, or what the ledgers hold, differs"
            -- the same breach, shown by an act with another field or by another act altogether, when the act itself showed it
            | ra.anClass == CBreached
            , not (Text.isPrefixOf "WAITUNTIL" (last path))
            , ra.anExpired == fromAns.anExpired
            , ra.anMatched > fromAns.anMatched
            , not (null ra.anReveal)
            , ra.anReveal /= ta.anReveal = Just "the breach is the same, shown by an act with another field"
            -- an act that the graph offers and that the run, taking it on the path of the source, passes over
            | not isTick
            , ra.anMatched <= fromAns.anMatched
            , ra.anExpired == fromAns.anExpired = Just "the graph offers an act that the run passes over"
            | otherwise = Nothing
      let replayed = Map.fromList (zip requests replayAnswers)
          futures =
            [ Finding kind (map eventText h) (render1 ans <> "\n--- the state's own path gives:\n" <> Text.intercalate "\n--- or:\n" (map (.anSig) as))
            | h <- nodes
            , let rs = replaysOf h
            , not (null rs)
            , Just ans <- [Map.lookup h nodeAnswer]
            , let as = [ a | r <- rs, Just a <- [Map.lookup r replayed] ]
            , not (any (\ a -> a.anSig == ans.anSig) as)
            , let withoutProvisional = Text.replace " | provisional" ""
                  sameButProvisional = any (\ a -> a.anClass == CBreached && withoutProvisional a.anSig == withoutProvisional ans.anSig) as
                  whoDiffers
                    | ans.anClass /= CBreached || any ((/= CBreached) . (.anClass)) as = ""
                    | sameButProvisional = ", the breach is the same, final in the run and provisional in the state"
                    | otherwise = ", who fails or in what order differs"
                  kind = "one state, two futures: after the same act the run is " <> className ans.anClass <> " and the state's own path is " <> Text.intercalate " or " (nub (map (className . (.anClass)) as)) <> whoDiffers ]
          walked = length [ () | h <- nodes, Map.member h candsAll ]
      let answers = Map.elems nodeAnswer
          verdicts = Map.fromListWith (+) [ (a.anClass, 1 :: Int) | a <- answers ]
          expiredOf h = maybe 0 (.anExpired) (Map.lookup h nodeAnswer)
          late = length [ () | h@(_ : _) <- nodes, EAct {} <- [last h], expiredOf h > expiredOf (init h) ]
          missed = length [ () | h <- nodes, expiredOf h > 0 ]
          tied = length [ () | h <- nodes, or (zipWith (\ a b -> eventAt a == eventAt b) h (drop 1 h)) ]
      debug <- lookupEnv "L4_EXPLORE_RUN_DEBUG"
      debugMode <- lookupEnv "L4_EXPLORE_RUN_DEBUG_MODE"
      when (debug == Just (Text.unpack s.sLabel) && Just (Text.unpack modeName) == (debugMode <|> Just "regions")) $ do
        let out = Text.unlines $
              [ "state " <> tshow st.snId <> " clock " <> tshow st.snClock <> " path " <> Text.intercalate "; " st.snEvents <> " :: " <> maybe "?" (.anSig) (Map.lookup st.snId stateAnswer) | st <- states ]
              <> [ "edge " <> tshow t.tnFrom <> " --" <> t.tnLabel <> "--> " <> tshow t.tnTo <> " " <> tshow t.tnKind | t <- g.gTransitions ]
              <> [ "node " <> Text.intercalate "; " (map eventText h) <> " => run " <> maybe "?" (.anSig) (Map.lookup h nodeAnswer) <> " cands " <> tshow (Map.lookup h candsAll) | h <- nodes ]
        dbgFile <- lookupEnv "L4_EXPLORE_RUN_DEBUG_FILE"
        Text.writeFile (fromMaybe "evr-debug.txt" dbgFile) out
        Text.writeFile (fromMaybe "evr-debug.txt" dbgFile <> ".l4") s.sSource
      closed <- if s.sRepeats then Just . null . (.cvStops) . (.gCoverage) <$> closure s else pure Nothing
      -- the shape is kept only for the twins, and worked out here, so that the graph (a position in each state) is not kept with it
      let isTwin = any (\ (a0, b0) -> s.sLabel == a0 || s.sLabel == b0) twins
          shape = shapeOf g
      when isTwin (() <$ evaluate (length (show shape)))
      pure Result
        { rLabel = s.sLabel
        , rMode = modeName
        , rRefused = Nothing
        , rSaid = said
        , rStates = length states
        , rNodes = length nodes
        , rWalked = walked
        , rErrored = length [ () | a <- answers, a.anClass == CErrored ]
        , rFindings = findings1 <> futures <> claims <> edgeFindings
        , rVerdicts = verdicts
        , rMissed = missed
        , rLate = late
        , rTied = tied
        , rClosed = closed
        , rSize = Text.length s.sSource
        , rSkipped = length [ () | h@(_ : _) <- nodes, not (Map.member h candsAll), not (Map.member (init h) candsAll), Just a <- [Map.lookup h nodeAnswer], a.anClass /= CErrored ]
        , rEdges = Map.size g.gEdgeEvents
        , rEdgesReplayed = length edgeReplayed
        , rEdgesRefused = edgeRefused
        , rEdgesBySibling = edgeBySibling
        , rEdgesSkipped = length edgeCandidates - length edgeRequests + (length edgeRequests - edgeRefused - length edgeReplayed)
        , rWaitingCompared = length [ () | not (inputActContract s.sLabel), st <- states, Just ans <- [Map.lookup st.snId stateAnswer], ans.anClass == CWaiting ]
        , rCellsCompared = sum [ length st.snLedger | st <- states, Map.member st.snId stateAnswer ]
        , rShape = if isTwin then Just shape else Nothing }
  where
    closure subj = do
      eg <- exploreSubject Regions Nothing (20, 200) subj
      either (\ why -> fail (Text.unpack why)) pure eg

-- ---------------------------------------------------------------------------
-- 6. The table

data Row = Row
  { rwKind :: Text
  , rwMode :: Text
  , rwCount :: Map.Map Said Int
  , rwContracts :: Set.Set Text
  , rwSilentContracts :: Set.Set Text
  , rwSmallest :: Map.Map Said (Int, Text, Text)
  }

countOf :: Said -> Row -> Int
countOf w rw = Map.findWithDefault 0 w rw.rwCount

rowsOf :: [Result] -> [Row]
rowsOf results = Map.elems (Map.fromListWith merge
  [ ((mode, kind), Row kind mode (Map.singleton r.rSaid 1) (Set.singleton r.rLabel)
      (if r.rSaid == Silent then Set.singleton r.rLabel else Set.empty) (Map.singleton r.rSaid here))
  | r <- results, let mode = r.rMode, f <- r.rFindings, let kind = f.fKind, let here = (r.rSize, r.rLabel, Text.unwords (take 5 f.fHistory)) ])
  where
    merge a b = Row a.rwKind a.rwMode (Map.unionWith (+) a.rwCount b.rwCount) (a.rwContracts <> b.rwContracts)
      (a.rwSilentContracts <> b.rwSilentContracts) (Map.unionWith min a.rwSmallest b.rwSmallest)

tableOf :: [Text] -> [Result] -> [Text]
tableOf scopeLines results =
  readme <> scopeLines <>
  [ "explore against run: " <> tshow (length results) <> " explorations of " <> tshow (Set.size (Set.fromList (map (.rLabel) results))) <> " contracts"
  , "histories (every prefix counted once): " <> tshow (sum (map (.rNodes) results)) <> ", walked to a state: " <> tshow (sum (map (.rWalked) results)) <> ", refused by the evaluator: " <> tshow (sum (map (.rErrored) results)) <> ", not walked because the history before them had no state: " <> tshow (sum (map (.rSkipped) results))
  , "edges drawn: " <> tshow (sum (map (.rEdges) results)) <> ", replayed against the run (those that are not the first path to their state): " <> tshow (sum (map (.rEdgesReplayed) results)) <> ", refused by the evaluator: " <> tshow (sum (map (.rEdgesRefused) results)) <> ", not replayed because the event is not a history of the graph (earlier than the clock of its source, or at it for the tick that settles a breach, or a tick that crosses no deadline on that path): " <> tshow (sum (map (.rEdgesSkipped) results))
  , "edges that disagree with their own target and pass only because another target of their label agrees: " <> tshow (sum (map (.rEdgesBySibling) results)) <> " (a state is visited again at an earlier clock, so a label can have several targets; a rise is an edge to a wrong state or a second visit of a state: look at the edges before updating the file)"
  , "states drawn: " <> tshow (sum (map (.rStates) results)) <> ", of them waiting and compared with the run's print of the waiting position: " <> tshow (sum (map (.rWaitingCompared) results)) <> "; ledger cells they keep, compared with the run's: " <> tshow (sum (map (.rCellsCompared) results))
  , "with a missed deadline: " <> tshow (sum (map (.rMissed) results)) <> ", with a late act: " <> tshow (sum (map (.rLate) results)) <> ", with two events at one instant: " <> tshow (sum (map (.rTied) results))
  , "runs by verdict: " <> Text.intercalate ", " [ className c <> " " <> tshow n | c <- [CFulfilled, CBreached, CWaiting, CErrored], let n = sum [ Map.findWithDefault 0 c r.rVerdicts | r <- results ] ]
  , "contracts with a history that ends: " <> Text.intercalate ", " [ className c <> " " <> tshow n | c <- [CFulfilled, CBreached, CWaiting], let n = Set.size (Set.fromList [ r.rLabel | r <- results, Map.findWithDefault 0 c r.rVerdicts > 0 ]) ]
  , "the explorer refused aloud: " <> tshow (length [ () | r <- results, isJust r.rRefused ])
  , "repeating contracts: " <> Text.intercalate "; " [ r.rLabel <> (if c then " closes in " <> tshow r.rStates <> " states" else " DOES NOT CLOSE") | r <- results, Just c <- [r.rClosed], r.rMode == "regions" ]
  , ""
  , "mode\tkind\tloud\tsaid\tsilent\tcontracts\tsmallest silent contract, after\tsmallest said contract, after\tsmallest loud contract, after" ]
  <> [ Text.intercalate "\t" [rw.rwMode, rw.rwKind, tshow (countOf Loud rw), tshow (countOf Noted rw), tshow (countOf Silent rw), tshow (Set.size rw.rwContracts)
                             , name (Map.lookup Silent rw.rwSmallest), name (Map.lookup Noted rw.rwSmallest), name (Map.lookup Loud rw.rwSmallest)]
     | rw <- sortOn (\ x -> (x.rwMode, x.rwKind)) (rowsOf results) ]
  <> [ "", "what the key left out of each silent kind, by silent contract (the note's text is in `silentNotes` and is printed by a run: it says whether the evaluator hands the fact over, as read on the day it was written):" ]
  <> [ rw.rwMode <> "\t" <> rw.rwKind <> "\t" <> maybe "NO NOTE: write one in silentNotes" (("note: " <>) . fst) n <> " [" <> Text.intercalate "; " cs <> "]"
     | rw <- sortOn (\ x -> (x.rwMode, x.rwKind)) (rowsOf results), countOf Silent rw > 0
     , (n, cs) <- Map.toList (Map.fromListWith (flip (<>)) [ (noteFor rw.rwKind c, [c]) | c <- Set.toList rw.rwSilentContracts ]) ]
  <> [ "", "pending: " <> pendingOwed results ]
  where
    name = maybe "-" (\ (_, l, h) -> l <> " after " <> h)
    readme =
      [ "How to read this file (it is the output of ExploreAgainstRunSpec, pinned: the test fails when it changes)."
      , "A kind is a way the graph of `l4 explore` differs from what `l4 run` says of a history; the counts are histories (edges in the `an edge` rows, pairs of contracts in the twin rows)."
      , "loud: `l4 explore` exits other than 0 on that contract (it says it left something undrawn)."
      , "said: exit 0, and its coverage line or a state names something dropped, merged by name or not read."
      , "silent: exit 0, nothing said: the dangerous column."
      , "mode `grid 1` is a whole instant at a time, `regions` the default."
      , "`no step`: the run takes an event that no edge of the graph offers."
      , "`one state, two futures`: two histories the graph puts in one state, which `l4 run` tells apart one act on."
      , "`an edge`: the edge to a state, replayed as its own history, is not what its target says; an edge for an act that the run passes over is one too."
      , "`the state's claim`: what a state says of itself (breached, by whom; fulfilled; what it waits on; the ledger cells it keeps) is not what `l4 run` says of the path that first reached it."
      , "`the run misses a deadline and the graph draws no tick`: a deadline lapses in the run and no state the history can be in has a tick."
      , "On a failure, read the contracts and the examples that the run prints under the table before judging: a count up, a new kind, a kind turned quieter or silent is likely a regression;"
      , "a count down or a kind gone is a fix only if the examples show why (a change that makes the walk or the reader of breaches see less moves the table the same way); take the row out, and say which fix;"
      , "a silent contract needs its note in `silentNotes` (named here, its text printed by a run): which fact the key leaves out, and whether the evaluator hands it over."
      , "" ]

-- | The first twin of #1192: a contract whose act is an input of the rule. Its waiting states are not compared with the run's print of the position.
inputActContract :: Text -> Bool
inputActContract = Text.isPrefixOf "#1192: an act that is an input of the rule"

-- | The note for a silent contract of a kind, as its name and its text: found by the label of the contract and the
-- kind together (a contract that was silent in one way and is now silent in another has no note for the new way, so
-- the test fails until somebody has looked), by the kind alone for the two that many contracts of the generator show,
-- and for a twin by the label.
noteFor :: Text -> Text -> Maybe (Text, Text)
noteFor kind label
  | "bisimilar" `Text.isInfixOf` kind = Nothing
  | "the same contract written out" `Text.isInfixOf` kind = listToMaybe [ (prefix, n) | (prefix, n) <- twinNotes, prefix `Text.isPrefixOf` label ]
  | Just n <- byLabel = Just n
  | otherwise = Nothing
  where
    -- the longest name that starts the label (a name that starts another is the shorter, so the longer is taken first), and only if its kind is this one
    byLabel = case sortOn (\ (prefix, _, _) -> negate (Text.length prefix)) [ e | e@(prefix, _, _) <- silentNotes, prefix `Text.isPrefixOf` label ] of
      ((prefix, kinds, n) : _) | any (`Text.isInfixOf` kind) kinds -> Just (prefix, n)
      _ -> Nothing

twinNotes :: [(Text, Text)]
twinNotes =
  [ ( "#1192"
    , "which act a breach was of, when the act is an input of the rule that states it (legalese/l4-ide#1192): the text of a breached position prints the input by its name, so two breaches of different acts are one state; the evaluator's verdict prints the same for both (MUST a), so a run cannot tell them apart either, and no verdict can change (EXPLORER-IDENTITY.md, section 3): the graph has one state fewer than the contract written out" ) ]

-- | The fact the key leaves out of each silent kind, one line each, and what the evaluator hands over.
-- Each line says what was read to write it; where a reviewer tried the fact in a scratch copy it says so, and no mend was built.
-- The name of a note is the start of the label of the contracts it is for; the second part is what, in the name of a kind, makes it
-- this note's kind.
silentNotes :: [(Text, [Text], Text)]
silentNotes =
  [ ( "#1457 class 1"
    , ["the breach differs in who fails"]
    , "a side lost inside what still runs, once the position is in breach (legalese/l4-ide#1457 section 1): lostFailureEntries answers [] for a breached residual (L4/Lts/Explore.hs); a reviewer's trial of asking it for a breached residual too took this kind's findings away in this test (2026-12-28), so the evaluator hands the fact over; no mend was built" )
  , ( "#1457 class 2"
    , ["one state, two futures: after the same act the run is breached and the state's own path is breached"]
    , "how the duties that still wait are joined, and on which side each is (legalese/l4-ide#1457 section 2): the side of a waiting norm is in the log (nkSides, EvaluateLazy/DeonticStep.hs); a reviewer's trial of adding the nkSides of each waiting step took its findings away in this test (2026-12-28); that the log says how the duties are joined was not checked" )
  , ( "#1457 class 3"
    , ["one state, two futures: after the same act the run is breached and the state's own path is breached"]
    , "which side what is left is on (legalese/l4-ide#1457 section 3): the key names the side of a lost failure and not of what remains; the side of each waiting norm is in the log (nkSides, EvaluateLazy/DeonticStep.hs); a reviewer's trial of adding it to the key took the finding away in this test (2026-12-28)" )
  , ( "#1457 class 4"
    , ["the breach differs in who fails", "one state, two futures"]
    , "the side of a BREACH a barrier declares (legalese/l4-ide#1457 section 4); whether the log hands it over was not checked" )
  ]

-- | What the contract under an @UNTIL@ did: a pending row of the table.
pendingOwed :: [Result] -> Text
pendingOwed results = case [ r | r <- results, "owed: " `Text.isPrefixOf` r.rLabel ] of
  (r : _) | Just why <- r.rRefused ->
    "owed.l4 (two positions that print alike under an UNTIL, a part later) is refused aloud, so its kind cannot show: " <> Text.take 80 why <> "; it matters once explore reads endings"
  (_ : _) -> "owed.l4 is NOT refused aloud: its positions are now drawn, and the kind it stands for must be counted"
  [] -> "owed.l4 was not run"

-- | The text of each note a silent contract of this run uses (printed, not pinned: the pinned table names the note).
notesOf :: [Result] -> [Text]
notesOf results =
  concat [ [ "--- note: " <> name, "    " <> text ] | (name, text) <- nubOrdOn fst [ n | rw <- rowsOf results, c <- Set.toList rw.rwSilentContracts, Just n <- [noteFor rw.rwKind c] ] ]
  where nubOrdOn f = Map.elems . Map.fromList . map (\ x -> (f x, x))

-- | For each kind, which contracts show it and how often (printed, not pinned): a row of the table names only the smallest contract,
-- which says nothing of which contracts a change made worse.
contractsOf :: [Result] -> [Text]
contractsOf results =
  [ "--- contracts, " <> mode <> ", " <> kind <> ": " <> Text.intercalate "; " [ label <> " (" <> tshow n <> ")" | (label, n) <- take 12 (sortOn (negate . snd) (Map.toList byLabel)) ]
      <> (if Map.size byLabel > 12 then "; and " <> tshow (Map.size byLabel - 12) <> " more" else "")
  | ((mode, kind), byLabel) <- Map.toList (Map.fromListWith (Map.unionWith (+))
      [ ((r.rMode, f.fKind), Map.singleton r.rLabel (1 :: Int)) | r <- results, f <- r.rFindings ]) ]

-- | What differs, for one example of each kind (printed, not pinned).
examplesOf :: [Result] -> [Text]
examplesOf results =
  concat
    [ [ "--- " <> r.rMode <> ", " <> kind <> ": " <> r.rLabel <> (case r.rSaid of Loud -> " (loud)"; Noted -> " (said, exit 0)"; Silent -> " (SILENT)")
      , "    after: " <> Text.intercalate " / " f.fHistory
      , "    " <> Text.replace "\n" "\n    " f.fDetail ]
    | ((_, kind), (_, r, f)) <- Map.toList (Map.fromListWith (\ new old -> if fst3 new < fst3 old then new else old)
        [ ((r.rMode, f.fKind), (if r.rSaid == Silent then 0 else 1 :: Int, r, f)) | r <- results, f <- r.rFindings ]) ]
  where
    fst3 (a, _, _) = a

-- | The pinned table of the run in CI, and of the full run (@L4_EXPLORE_RUN_SCOPE=full@, which is
-- long and is run by hand on a build host).
goldenFile :: Bool -> FilePath
goldenFile full = if full then "test/golden/explore-against-run-full.txt" else "test/golden/explore-against-run.txt"

checkGolden :: Bool -> [Text] -> IO ()
checkGolden full actual = do
  inPackage <- doesDirectoryExist "test"
  let path = if inPackage then goldenFile full else "jl4-core/" <> goldenFile full
  exists <- doesFileExist path
  if not exists
    then do
      createDirectoryIfMissing True (takeDirectory path)
      Text.writeFile path (Text.unlines actual)
      expectationFailure ("wrote " <> path <> " (" <> show (length actual) <> " lines): read it, commit it, and run again")
    else do
      expected <- Text.lines <$> Text.readFile path
      when (expected /= actual) $
        expectationFailure $ unlines $
          [ path <> " differs: " <> show (length expected) <> " lines there, " <> show (length actual) <> " now" ]
          <> map Text.unpack (classify expected actual)
          <> [ "the count of edges that pass only through a sibling moved: it is an edge to a wrong state that no row shows, or a state visited a second time; look at the edges (the drawing may be right)"
             | any ("edges that disagree with their own target" `Text.isPrefixOf`) (filter (`notElem` expected) actual) ]
          <> [ "a line above the table moved (" <> unwords [ Text.unpack (Text.takeWhile (/= ':') l) | l <- filter (`notElem` expected) actual, not ("\t" `Text.isInfixOf` l), not (Text.null l), not ("edges that disagree with their own target" `Text.isPrefixOf` l) ] <> "): if no row changed, the drawing changed and no kind did; read the lines before updating the file: 'repeating contracts' moving means a rule that comes round closes in another number of states or no longer closes (legalese/l4-ide#1358), 'states drawn' and 'edges drawn' depend on how the evaluator numbers heap addresses (#1383) as well as on the explorer"
             | any (\ l -> not ("\t" `Text.isInfixOf` l) && not ("edges that disagree with their own target" `Text.isPrefixOf` l)) (filter (`notElem` expected) actual) ]
          <> [ "if you changed the contracts of SmallScopeSpec and not the explorer, a row can move because a contract joined the sample (by the hash of its label) or left it; the contracts of each kind are printed above"
             , "to look closer at a contract: L4_EXPLORE_RUN_ONLY, L4_EXPLORE_RUN_DEBUG and L4_EXPLORE_RUN_PROGRESS (see the header of ExploreAgainstRunSpec.hs)" ]
          <> [ "in the file and not now:" ] <> map Text.unpack (filter (`notElem` actual) expected)
          <> [ "now and not in the file:" ] <> map Text.unpack (filter (`notElem` expected) actual)

-- | Say, for each row of the table that moved, what kind of move it is: a count up, a new kind, a kind
-- that turned from said to silent, a kind gone (a fix landed, or the check lost sight of it).
classify :: [Text] -> [Text] -> [Text]
classify expected actual =
  [ msg
  | key <- nub (Map.keys was <> Map.keys now)
  , msg <- case (Map.lookup key was, Map.lookup key now) of
      (Nothing, Just c@(_, _, sl)) -> ["NEW KIND " <> showKey key <> ": " <> showCounts c <> (if sl > 0 then " (SILENT)" else "")]
      (Just _, Nothing) -> ["KIND GONE " <> showKey key <> ": if a fix removed it, take its row out of the file and say which fix; if the walk lost sight of it, that is the failure"]
      (Just c0@(l0, n0, s0), Just c1@(l1, n1, s1))
        | c0 == c1 -> []
        | s1 > s0 && l1 + n1 < l0 + n0 -> [ "TURNED SILENT " <> showKey key <> ": " <> showCounts c0 <> " -> " <> showCounts c1 ]
        | l1 < l0 && n1 + s1 > n0 + s0 -> [ "QUIETER " <> showKey key <> ": " <> showCounts c0 <> " -> " <> showCounts c1 <> " (the exploration says less than it did: a repair taken out?)" ]
        | s1 > s0 || n1 > n0 || l1 > l0 -> [ "COUNT UP " <> showKey key <> ": " <> showCounts c0 <> " -> " <> showCounts c1 ]
        | otherwise -> [ "count down " <> showKey key <> ": " <> showCounts c0 <> " -> " <> showCounts c1 <> " (a fix, or the walk or the reader of breaches now sees less? read the contracts and the examples printed above, and say which fix, before updating the file)" ]
      (Nothing, Nothing) -> [] ]
  where
    was = rowsIn expected
    now = rowsIn actual
    showKey (m, k) = m <> ": " <> k
    showCounts (l, n, sl) = "loud " <> tshow l <> ", said " <> tshow n <> ", silent " <> tshow sl
    rowsIn :: [Text] -> Map.Map (Text, Text) (Int, Int, Int)
    rowsIn ls = Map.fromList
      [ ((m, k), (l, n, sl))
      | row <- ls
      , (m : k : l' : n' : s' : _) <- [Text.splitOn "\t" row]
      , Just l <- [readMaybe (Text.unpack l')], Just n <- [readMaybe (Text.unpack n')], Just sl <- [readMaybe (Text.unpack s')] ]

-- | Two contracts that are one, written two ways (the second has no call, no computed field): the graph
-- of each must have as many states and edges as the other, and be bisimilar to it (legalese/l4-ide#1383 and #1192).
twins :: [(Text, Text)]
twins =
  [ ("#1383: computed fields of the parties", "#1383: the same, fields written out")
  , ("#1192: an act that is an input of the rule", "#1192: the same, written out") ]

-- ---------------------------------------------------------------------------
-- 7. The specification

spec :: Spec
spec = describe "l4 explore against l4 run: every short history of a small contract" do
  scope <- runIO (lookupEnv "L4_EXPLORE_RUN_SCOPE" >>= \ v -> if v `elem` [Nothing, Just "ci", Just "full"] then pure v else fail "L4_EXPLORE_RUN_SCOPE is ci or full")
  only <- runIO (lookupEnv "L4_EXPLORE_RUN_ONLY")
  families <- runIO (lookupEnv "L4_EXPLORE_RUN_FAMILIES")
  let full = scope == Just "full"
      -- a quarter of the contracts of the generator's lists in CI, chosen by the label (so that a contract added to the lists joins
      -- the sample or not by its own label, and every other row stays where it was), all of them in the full run
      sampled xs = [ x | x <- xs, full || inSample x.sLabel ]
      scopeLines =
        [ if full
            then "scope: full (L4_EXPLORE_RUN_SCOPE=full): every contract of the generator's lists that does not take a number, every non-decreasing choice of three and of four instants from 0 to 3 for the shapes"
            else "scope: CI: a quarter of the contracts of the generator's lists, by a hash of the label, and all those with an anchor (" <> tshow (length (nodeSubjects blocks) - length (sampled (nodeSubjects blocks))) <> " of " <> tshow (length (nodeSubjects blocks)) <> " left out); of the lost-side lists, the MUST HENCE and SHANT ones, joined flat, by RAND or nested, with the repeating and folded forms of one of them (" <> tshow (length (lostSubjects True) - length (lostSubjects False)) <> " of " <> tshow (length (lostSubjects True)) <> " left out); every shape of the past (#1165 to #1457, with a fifth shape of its class 1), at the instants 0 0 0, 0 1 1, 0 2 2 and 0 0 3, and the hand-written anchors are in, always, two variants of #1457 (a pending side, a fold) on the one history of five events that shows each; the full scope is run on a build host by hand before any change to L4/Lts/Explore.hs or its key"
        , "contracts of this run with an anchor, by anchor: THE ARMING " <> tshow (anchored "THE ARMING") <> ", THE JOIN " <> tshow (anchored "THE JOIN") <> ", THE DEADLINE " <> tshow (anchored "THE DEADLINE")
        ]
      anchored a = length [ () | s <- subjects, a `Text.isInfixOf` s.sSource ]
      blocks = case scope of
        Just "full" -> blocksOf Full
        _ -> blocksOf Ci <> [Block "each barrier and each arming, alone" [ c | c <- singlesAll, any (`Text.isInfixOf` c.label) ["EVERY", "OF THE ARMING"] ] 2 2 [Tour, Late, Tied]]
      subjects =
        [ s | s <- sampled (nodeSubjects blocks) <> lostSubjects full <> shapeSubjects full <> handSubjects
        , maybe True (\ o -> any (`Text.isInfixOf` s.sLabel) (Text.splitOn "|" (Text.pack o))) only
        , maybe True (\ o -> s.sFamily `elem` Text.splitOn "," (Text.pack o)) families ]
  it ("holds the graph to the run for " <> show (length subjects) <> " contracts") do
    t0 <- getCPUTime
    results0 <- fmap concat $ forM subjects \ s -> do
      c0 <- getCPUTime
      r <- checkSubject (full || s.sFamily /= "generator") "regions" Regions s
      rg <- if s.sGrid then (: []) <$> checkSubject (full || s.sFamily /= "generator") "grid 1" (Grid 1) s else pure []
      c1 <- getCPUTime
      progress <- lookupEnv "L4_EXPLORE_RUN_PROGRESS"
      let line = Text.unpack s.sLabel <> ": " <> show (fromIntegral (c1 - c0) / (1e12 :: Double)) <> " s, " <> show (r.rStates) <> " states, " <> show (r.rNodes) <> " histories, " <> show (length r.rFindings) <> " findings, " <> show r.rMissed <> " histories with a missed deadline\n"
      maybe (pure ()) (\ f -> appendFile f line) progress
      mapM_ settle (r : rg)
      pure (r : rg)
    t1 <- getCPUTime
    -- a key that says too much: the same contract with its parties' fields computed, and written out, must draw
    -- the same graph (legalese/l4-ide#1383)
    let regionsOf l = [ r | r <- results0, r.rLabel == l, r.rMode == "regions" ]
        twinFindings = concat
          [ case (regionsOf a0, regionsOf b0) of
              ([a], [b]) ->
                let sameCounts = a.rStates == b.rStates && a.rEdges == b.rEdges
                    bisimilar = bisimilarShapes <$> a.rShape <*> b.rShape
                    beside = case bisimilar of
                      Just True -> "; the graphs are bisimilar"
                      Just False -> "; the graphs are not bisimilar"
                      Nothing -> ""
                    notBisimilar =
                      [ Finding (if sameCounts then "the graph is not bisimilar to the same contract written out, though it has as many states and edges" else "the graph is not bisimilar to the same contract written out, and it has other counts too") [] (tshow a.rStates <> " states and " <> tshow a.rEdges <> " edges against " <> tshow b.rStates <> " and " <> tshow b.rEdges) | bisimilar == Just False ]
                    counts =
                      [ Finding ("the graph has " <> (if x > y then "more" else "fewer") <> " " <> what <> " than the same contract written out") [] (tshow x <> " " <> what <> " against " <> tshow y <> beside)
                      | not sameCounts, (what, x, y) <- [("states", a.rStates, b.rStates), ("edges", a.rEdges, b.rEdges)], x /= y ]
                    fs = notBisimilar <> counts
                in [ (emptyResultNamed (a0 <> ", against the same written out") "regions") {rSaid = a.rSaid, rFindings = fs} | not (null fs) ]
              _ -> []
          | (a0, b0) <- twins ]
        results = results0 <> twinFindings
    let table = tableOf scopeLines results
    mapM_ (putStrLn . Text.unpack) (table <> examplesOf results <> contractsOf results <> notesOf results)
    putStrLn ("cpu seconds: " <> show ((fromIntegral (t1 - t0) :: Double) / 1e12))
    -- the pinned table first: it says which kind moved, and how
    if isJust only || isJust families
      then putStrLn "NOT CHECKED against the pinned table: L4_EXPLORE_RUN_ONLY or L4_EXPLORE_RUN_FAMILIES selects some of the contracts"
      else checkGolden full table
    -- what a run of this test has to have seen, or it proves little: a missed deadline, a late act, two events at one
    -- instant, and every verdict at the end of some history
    let whole = not (isJust only) && not (isJust families)
    when whole do
      sum (map (.rMissed) results) `shouldSatisfy` (> 0)
      sum (map (.rLate) results) `shouldSatisfy` (> 0)
      sum (map (.rTied) results) `shouldSatisfy` (> 0)
      sum (map (.rWaitingCompared) results) `shouldSatisfy` (> 0)
      sum (map (.rCellsCompared) results) `shouldSatisfy` (> 0)
      [ c | c <- [CFulfilled, CBreached, CWaiting], sum [ Map.findWithDefault 0 c r.rVerdicts | r <- results ] == 0 ] `shouldBe` []
      [ (rw.rwKind, c) | rw <- rowsOf results, c <- Set.toList rw.rwSilentContracts, isNothing (noteFor rw.rwKind c) ] `shouldBe` []

  it "tells two graphs that differ only in how many states they spend from two that differ in what they offer" do
    let ok = (False, False, [])
        bad = (False, True, ["carol"])
        -- a loop of two states and a loop of one are the same behaviour; an edge with another label, or a state that is breached, is not
        twoLoop = Shape 0 [(0, ok), (1, ok)] [(0, "a", 1), (1, "a", 0)]
        oneLoop = Shape 0 [(0, ok)] [(0, "a", 0)]
        otherLabel = Shape 0 [(0, ok)] [(0, "b", 0)]
        breached = Shape 0 [(0, ok), (1, bad)] [(0, "a", 1), (1, "a", 1)]
        fork = Shape 0 [(0, ok), (1, ok), (2, ok)] [(0, "a", 1), (0, "a", 2), (1, "b", 1), (2, "c", 2)]
        chain = Shape 0 [(0, ok), (1, ok)] [(0, "a", 1), (1, "b", 1)]
    bisimilarShapes twoLoop oneLoop `shouldBe` True
    bisimilarShapes oneLoop otherLabel `shouldBe` False
    bisimilarShapes oneLoop breached `shouldBe` False
    bisimilarShapes fork chain `shouldBe` False
