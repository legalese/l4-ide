{-# LANGUAGE StrictData #-}
-- | PHASE B of the exhaustive small run: every contract of one part and of two,
-- every list of up to three events over the contract's own parties and
-- actions, every cut of the list into calls, and two laws over all of them.
-- Phase A ("GeneratorCoverageSpec") says what the generator covers; this
-- module runs what it writes.
--
-- == The laws
--
--   * /Law 1/ (legalese/l4-ide#1260; #1273 for the later start): a run over
--     @xs ++ ys@ is the run over @ys@ of what @xs@ left, for every contract,
--     every list, every cut, empty calls and later starts included. Equality
--     is everything printed and serialised, and the notes and the ledger
--     (phase A's 'answerOf' and 'sidesOf'). It is checked in two passes: a
--     later call starts at the instant of the last event before it
--     ('AtLastEvent', what the manual asks for), and as late as it can, at the
--     instant of its own first event ('AtNextEvent'). legalese/l4-ide#1301
--     fixed #1273 (a deadline does not move when a contract is resumed late),
--     so the second pass is an ordinary pass: it is classified as the first is,
--     and a fault that shows only at a later start is in 'Unexplained' or in a
--     Silent class like any other. (Before #1301 it had a class of its own for
--     #1273; a rebase onto it emptied that class, and the class went.)
--   * /Law 2/ (new): the order of a roll, and of the sides of a @RAND@, decide
--     nothing. The same contract with the roll of every @EVERY@ written
--     backwards, and, separately, with the sides of every @RAND@ swapped, gives
--     the same verdict, the same two instants (effective and observed) and the
--     same blamed parties and deadlines, compared as law L1 of
--     "BreachClocksSpec" compares them: a compound still waiting prints its
--     operands in written order, so two residuals are compared only as
--     "still waiting". Law 2 makes one call over all the events and never cuts
--     them, so a roll kept in a group across calls is not tested by it.
--
-- == What is enumerated
--
-- Contracts: those of the generator of phase A ('baseKinds' and its
-- relatives), alone and, at the larger scopes, in pairs joined by @RAND@ and by
-- @ROR@ in both orders. Lists: every list of up to three events, each event
-- one of the contract's parties doing its action, an idle @WAITUNTIL@, or the
-- one act no obligation takes. (The act no obligation takes is left out of
-- the lists of three at the scopes where the table says so, to keep their
-- size down.) Instants: along a grid made of the clock, each deadline the
-- contract's text names, the instant before it (when that is above 0) and the
-- instant after it, by order and ties and not by number. Three of the weakly
-- increasing assignments are run ('Tour' from the instant before the first
-- deadline, 'Late' from the deadline itself, and 'Tied' all on it); one more,
-- every event at the clock ('Zero'), is in no scope, because it would take the
-- full scope to 4.6 million runs (@L4_SMALL_PROFILES@ asks for it). Every
-- assignment ('Weak')
-- is 9.6 times the runs at ci and 23.4 times at full (@L4_SMALL_ALL_TIMES=1
-- L4_SMALL_SIZE_ONLY=1@ counts it). 'Tour' reaches the core case of a barrier
-- that carries its join from one call to the next: a member acts, the call
-- ends, and the other acts on time at a later instant; a test says that every
-- barrier of two members at ci has such a list. Cuts: into two at every place,
-- the end included (the second call empty) and the start (the first call
-- empty), and into three at every pair of places, empty calls included; for a
-- list of three events a call for every event is among them.
--
-- == How a cut is classified
--
-- Phase A's 'c2ClassOf' puts every cut in the class phase A's C2 puts it in,
-- in both passes, so that a known exception has one name in both modules
-- ('Loud', 'LostSide', 'RefuseInOr', 'SilentNoRor', 'SilentWithRor',
-- 'LedgerDiffers', 'NoteOnly', 'Unexplained', and 'SameWaiting', which is no
-- difference). A barrier waits at a cut only when something happens to it after
-- the cut ('barrierWaits': a later call holds an event of its members' action
-- or an event stamped past a deadline of theirs), told from the deontic log of
-- the first events run alone ('classify'). A waiting barrier is tested before
-- 'LostSide' and 'RefuseInOr', so that a lost side across a call where a group
-- waited is a Silent class (#1266's, none since legalese/l4-ide#1315), and
-- 'LostSide' is a lost side with no group waiting. 'LedgerDiffers' needs a
-- @RECORD@, @COMMIT@ or @ATTEST@ on a side of an @ROR@, and 'NoteOnly' an @ROR@
-- with a @REFUSE@ operand;
-- the same answers with other notes or another ledger are 'Unexplained'.
-- Each class is counted loud (the calls stop with an error or a refusal) and
-- silent (they answer), and a cut that answers @FULFILLED@ where the one run
-- does not is counted apart, by class and pass.
--
-- The notes of a run are compared with its ledger ('sidesOf') and they are
-- real: a run that notes that an obligation was entered after its own deadline
-- gives the same notes in the CLI as in this harness, whatever the module's size,
-- the trace policy or the deontic log (a test runs it under the CLI's policy).
-- Until legalese/l4-ide#1337 one run gave that note for a duty of a side of an
-- @ROR@ that was already lost, and a cut at the instant of the arming did not: the
-- notes-only cuts of 'LedgerDiffers' and all of 'Unexplained', none of which is
-- left. Those of 'NoteOnly' are: an @ROR@ with a @REFUSE@ operand runs its sides one
-- after the other. The table says, for 'LedgerDiffers', in how many cuts the ledger
-- differs and in how many only other notes do.
--
-- In law 2, a difference of a roll's order in a barrier whose members complete
-- at one instant is told from any other by what it is ('barrierTie'): two
-- members of one barrier act on time at one instant. That is a property of the
-- events, not of the difference: a difference elsewhere in a contract with such
-- a barrier is called #1181 too, which is why every case of it is read (the 12
-- at full were all #1181). Two refusals are equal, whatever they say: that is
-- Strategy's ruling (2026-12-24), and not this module's. No rule says which of
-- two refusals is reported, so law 2 compares a refusal as "refused" and not by
-- its text ('l2Key').
--
-- == Pins and the golden file
--
-- Every count of every class is pinned for the @ci@ scope ('pinsFor'), and a
-- cut that answers @FULFILLED@ where the one run does not is pinned at none in
-- both passes. The classes of #1266 ('Loud', 'SilentNoRor', 'SilentWithRor')
-- are pinned at zero since legalese/l4-ide#1315 (merged 2026-12-24), so a pin
-- that fails is a fault that has come back; so is the class of #1181 at the full
-- scope (the @ci@ scope's law 2 never reached it: its pin was zero before #1315
-- too, and #1315's own @run-tie.l4@ is what holds it there). 'LostSide' is a listed
-- exception (Strategy's ruling, 2026-12-24: the answer of a call that ends with an
-- open @ROR@ has to show the lost side while the other side can still fail at that
-- instant); before #1315 every case of it at the @ci@ scope held a barrier on a
-- side of the @ROR@, and none is left now that the call keeps the group, so its pin
-- of zero names the next one.
-- 'LedgerDiffers' is legalese/l4-ide#1260 case 3, at zero since
-- legalese/l4-ide#1342 (its notes since #1337). The golden file
-- ('goldenFile') holds, for each class and pass (or law-2 change) and
-- contract, the number of cuts and the sum of the hashes of their identities,
-- an identity being the contract, the events, the cut and the answer: so a
-- cut that moves between classes, or whose answer changes within one, moves a
-- line. The full scope has no golden file: a merge writes @identities.txt@ in
-- the directory of the shards, the same lines for the whole run, so that two
-- runs can be diffed by class and contract.
--
-- == Scopes and what they cost
--
-- @L4_SMALL_SCOPE@ is @ci@ (the default, a few tens of thousands of runs, in
-- the gate: the pairs of 5 kinds with lists of up to two events, and one pair
-- with lists of up to three, 'ciRegression'), @full@ (every contract the
-- generator writes of one part, and the pairs of its 13 core kinds) or
-- @nightly@ (three parts of 12 kinds: only its size is stated, and it is not
-- run). The type checker is most of the time. A module holds up to 1,500
-- directives, the events of a run are given by one named list per run and
-- @take@/@drop@ slices of it, and every run is in process.
-- @L4_SMALL_SIZE_ONLY=1@ states a scope's size and runs nothing,
-- @L4_SMALL_PROFILES=Tour,Late@ takes the assignments from the environment, and
-- @L4_SMALL_ONLY=a|b@ keeps only the contracts whose label holds @a@ or @b@
-- (labels hold commas, so the separator is a bar; a way to read a class again,
-- whole). The @full@ scope is meant to run as several processes of the test
-- program, each of them one share (@L4_SMALL_SHARD=i/N@, @L4_SMALL_OUT=file@),
-- and the shares are merged and the table printed with @L4_SMALL_MERGE=dir@. A
-- share writes its file as it goes: after every module one line with its counts
-- and the first three whole cases of what is neither an agreement nor a known
-- class, and at the end its totals. A file with no totals is a share that was
-- stopped; the merge sums what is there, says @PARTIAL: shard i stopped after
-- module m of M@, and does not check the pins.
module SmallScopeSpec
  ( spec
    -- * What ExploreAgainstRunSpec reuses: the same contracts, lists of events and instants
  , Block (..), Scope (..), Job (..), Sym (..), Profile (..), blocksOf, jobsOf, singlesAll
  ) where

import Control.Exception (evaluate)
import Control.Monad (forM, forM_, unless, when)
import Data.Bits (xor)
import Data.Char (isDigit, ord)
import Data.Foldable (for_)
import Data.IORef (atomicModifyIORef', newIORef, readIORef)
import Data.List (isPrefixOf, nub, nubBy, sort, sortOn, (\\))
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe, isJust)
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.IO as Text
import Data.Time (diffUTCTime, getCurrentTime)
import Data.Word (Word64)
import System.CPUTime (getCPUTime)
import System.Directory (createDirectoryIfMissing, doesDirectoryExist, doesFileExist, listDirectory)
import System.Environment (lookupEnv)
import System.FilePath (takeDirectory)
import Test.Hspec
import Text.Read (readMaybe)

import L4.API.VirtualFS (checkWithImports, vfsFromList)
import L4.EvaluateLazy (EvalDirectiveResult (..), execEvalModuleWithDeonticLog, execEvalModuleWithEnv, resolveEvalConfig)
import L4.EvaluateLazy.DeonticStep (DeonticStep)
import L4.EvaluateLazy.Machine (emptyEnvironment)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.TracePolicy (apiDefaultPolicy, cliDefaultPolicy)

import qualified BreachClocksSpec as BC
import GeneratorCoverageSpec
  ( Anch (..), C2Class (..), Case (..), Ev (..), Form (..), GJoin (..), Guard (..), Node (..), Win (..)
  , actors, answerOf, barrierWaits, baseKinds, c2ClassOf, classify, coreKindNames, descendants, groupDeadlines
  , droppedKinds, dur, evText, fixedNow, groupGrid, header, instantAt, isRefusal, joinDur, mk, mkCase
  , nameCount, nestKinds, openAt, refusalOf, render, repeatKinds, ruleName, selfMark
  , sidesOf, takesNumber, tshow, wrappedKinds )

-- ---------------------------------------------------------------------------
-- 1. What is enumerated

-- | A slot of an event list: a party doing its action (their numbers, as the
-- generator numbers them), an idle tick, or the one act no obligation takes.
data Sym = SAct Int Int | STick | SWrong Int
  deriving stock (Eq, Show)

-- | The symbols a contract's lists are made of: each part's party doing its
-- action, an idle @WAITUNTIL@, and one act no obligation takes (done by the
-- first party, or by @P0@ when a contract has none).
symbolsOf :: Node -> [Sym]
symbolsOf root = [ SAct p a | (p, a) <- actors root ] <> [STick, SWrong wrongBy]
  where
    wrongBy = case actors root of
      ((p, _) : _) -> p
      []           -> 0

-- | Every list of up to @mx@ symbols, shortest first; the act no obligation
-- takes is left out of the lists longer than @wrongTo@.
symLists :: Int -> Int -> [Sym] -> [[Sym]]
symLists mx wrongTo as = concat [ sequence (replicate n (if n <= wrongTo then as else filter (not . isWrong) as)) | n <- [0 .. mx] ]
  where
    isWrong = \ case
      SWrong _ -> True
      SAct {}  -> False
      STick    -> False

-- | A number the generator wrote, read back from its own text so that the two
-- cannot disagree.
num :: Text -> Int
num t = fromMaybe 0 (readMaybe (Text.unpack t))

-- | The instants a contract's own text names as a deadline, an opening, a
-- join deadline or the instant a guard compares with, in order and without
-- repeats. A chain of @HENCE@s counts its offsets from when it is armed, which
-- the events decide; these are the contract's literals, and the grid below is
-- made of them.
deadlinesOf :: Node -> [Int]
deadlinesOf root = sort (nub (concatMap here (descendants root)))
  where
    here (Node i f) = case f of
      FDuty _ w g _ _ -> windowOf i w <> guardOf g
      FGroup _ j k each _ _ _ -> groupDeadlines i k each <> joinOf i j
      FAnd {}    -> []
      FOr {}     -> []
      FTerm {}   -> []
      FRecord {} -> []
      FIf {}     -> []
      FSelf {}   -> []
    guardOf = \ case
      NoGuard      -> []
      InstantGuard -> [2]
      RecallGuard  -> []
    joinOf i = \ case
      NoJoin     -> []
      Once       -> []
      OnceWithin -> [num (joinDur i)]
      Upon       -> []
      UponWithin -> [num (joinDur i)]
    -- a window edge counts from an instant the text names, or from the arming
    edge i d a = case a of
      OfInstant -> [num (instantAt i), num (instantAt i) + d]
      _         -> [d]
    windowOf i = \ case
      NoWin             -> []
      Within a          -> edge i (num (dur i)) a
      WithinParam a     -> edge i (num (dur i)) a
      After a           -> edge i (num (openAt i)) a
      AfterWithin a1 a2 -> edge i (num (openAt i)) a1 <> edge i (num (dur i)) a2

-- | The grid events are placed on: the clock (0), each deadline of the
-- contract, the instant before it (when that is above 0) and the instant after
-- it, in order. An act on a grid point is early, on the deadline, or just late;
-- the instant before is where a second member can act on time at an instant
-- later than the first's.
instantsOf :: Node -> [Int]
instantsOf root = sort (nub (0 : concat [ [ d - 1 | d > 1 ] <> [d, d + 1] | d <- deadlinesOf root ]))

-- | The first deadline of a contract's text (0 when it names none).
firstDeadline :: Node -> Int
firstDeadline root = case deadlinesOf root of
  (d : _) -> d
  []      -> 0

-- | How a list of @n@ events is given its instants. Each is a weakly
-- increasing run along the grid ('instantsOf'), by order and ties, not by
-- number. Let @d@ be the contract's first deadline.
--
--   * 'Tour': strictly later each time, one grid point further on for each
--     event, from the instant before @d@: a first act early, a second on time
--     at a later instant (or on @d@), a third on or just after it; at the last
--     grid point the run stays there, tied.
--   * 'Late': the same from @d@ itself: an act on the deadline, one just late.
--   * 'Tied': every event at @d@, one tie across the whole list (and so across
--     every cut, and at every call's start).
--   * 'Zero': every event at the clock, 0, at the instant a contract is armed.
--   * 'Weak': every weakly increasing assignment from the grid. No scope runs
--     it (it is a factor of 9 or more the runs of the scope that has it);
--     @L4_SMALL_ALL_TIMES=1 L4_SMALL_SIZE_ONLY=1@ counts it.
data Profile = Tour | Late | Tied | Zero | Weak
  deriving stock (Eq, Show)

timesFor :: Profile -> Int -> Node -> [[Int]]
timesFor p n root = case p of
  Tour -> [[ at (ixOf (d - 1) + k) | k <- [0 .. n - 1] ]]
  Late -> [[ at (ixOf d + k) | k <- [0 .. n - 1] ]]
  Tied -> [replicate n d]
  Zero -> [replicate n 0]
  Weak -> weakly n is
  where
    is = instantsOf root
    d = firstDeadline root
    ixOf t = length (takeWhile (< t) is)
    at i = case drop (min i (length is - 1)) is of
      (t : _) -> t
      []      -> 0
    weakly :: Int -> [Int] -> [[Int]]
    weakly 0 _ = [[]]
    weakly m xs = [ x : rest | (k, x) <- zip [0 :: Int ..] xs, rest <- weakly (m - 1) (drop k xs) ]

-- | The two passes of law 1.
--
--   * 'AtLastEvent': a later call starts at the instant of the last event
--     before it (the start the manual asks for).
--   * 'AtNextEvent': a later call starts at the instant of its own first
--     event, or of the next event if it has none, so as late as it can
--     (legalese/l4-ide#1273); a cut whose calls would start where
--     'AtLastEvent' starts them is that pass's run and is not run again.
--
-- The first call starts at 0 in both.
data Pass = AtLastEvent | AtNextEvent
  deriving stock (Eq, Ord, Show)

passes :: [Pass]
passes = [AtLastEvent, AtNextEvent]

-- | The second law's two changes: every roll written backwards, and the sides
-- of every @RAND@ swapped.
data Variant = RollReversed | SidesSwapped
  deriving stock (Eq, Ord, Show)

variants :: [Variant]
variants = [RollReversed, SidesSwapped]

-- | A run: what one directive of a module does.
data Run
  = RWhole                -- ^ all the events in one call
  | RPrefix Int           -- ^ the first events alone, from 0: the state at a cut, for a contract with a barrier
  | RCut Pass [Int]       -- ^ in calls that end at these lengths
  | RVariant Variant      -- ^ all the events in one call, of the changed contract

-- | The ends of the calls of every cut of @n@ events: into two at every place
-- (the first call empty, the second empty), and into three at every pair of
-- places, empty calls included. For three events or fewer a call for every
-- event is one of these.
cutsOf :: Int -> [[Int]]
cutsOf n = [ [j, n] | j <- [0 .. n] ] <> [ [a, b, n] | a <- [0 .. n], b <- [a .. n] ]

-- | The instant each call starts at, for calls that end at @ends@ over events
-- at @ts@.
startsAt :: Pass -> [Int] -> [Int] -> [Int]
startsAt pass ts ends = [ start k a | (k, a) <- zip [0 :: Int ..] (take (length ends) (0 : ends)) ]
  where
    n = length ts
    timeAt i = case drop i ts of
      (t : _) -> Just t
      []      -> Nothing
    lastBefore a = if a <= 0 then 0 else fromMaybe 0 (timeAt (a - 1))
    start k a
      | k == 0 = 0
      | otherwise = case pass of
          AtLastEvent -> lastBefore a
          AtNextEvent -> fromMaybe (lastBefore a) (if a < n then timeAt a else Nothing)

anyNode :: (Form -> Bool) -> Node -> Bool
anyNode p root = or [ p f | Node _ f <- descendants root ]

hasBarrier, hasRoll, hasRand :: Node -> Bool
hasBarrier = anyNode \ case
  FGroup _ j _ _ _ _ _ -> j `elem` [Once, OnceWithin]
  _                    -> False
hasRoll = anyNode \ case
  FGroup _ _ k _ _ _ _ -> k >= 2
  _                    -> False
hasRand = anyNode \ case
  FAnd {} -> True
  _       -> False

-- | The runs of one contract over one list of events at given instants.
runsFor :: Node -> [Int] -> [Run]
runsFor root ts =
  [RWhole]
    <> [ RPrefix b | hasBarrier root, b <- [0 .. n - 1] ]
    <> [ RCut AtLastEvent e | e <- ces ]
    <> [ RCut AtNextEvent e | e <- ces, startsAt AtNextEvent ts e /= startsAt AtLastEvent ts e ]
    <> [ RVariant RollReversed | hasRoll root ]
    <> [ RVariant SidesSwapped | hasRand root ]
  where
    n = length ts
    ces = cutsOf n

-- | One contract, one list of events (by symbol) and the instants they are at.
data Job = Job
  { jobCase    :: Case
  , jobSyms    :: [Sym]
  , jobTimes   :: [Int]
  , jobProfile :: Profile
  , jobRuns    :: Int     -- ^ how many directives it takes
  }

jobEvents :: Job -> [Ev]
jobEvents j = zipWith evOf j.jobSyms j.jobTimes
  where
    evOf = \ case
      SAct p a  -> Act p a
      STick     -> Tick
      SWrong p  -> Wrong p

-- | A set of contracts, with the longest list of events they are run over and
-- how those are timed.
data Block = Block
  { blockName     :: Text
  , blockCases    :: [Case]
  , blockMaxLen   :: Int
  , blockWrongTo  :: Int     -- ^ the longest list that may hold the act no obligation takes
  , blockProfiles :: [Profile]
  }

jobsOf :: Block -> [Job]
jobsOf b =
  [ Job c syms ts prof (length (runsFor c.root ts))
  | c <- b.blockCases
  , syms <- symLists b.blockMaxLen b.blockWrongTo (symbolsOf c.root)
  , (prof, ts) <- nubBy (\ x y -> snd x == snd y) [ (p, t) | p <- b.blockProfiles, t <- timesFor p (length syms) c.root ] ]

-- | Cases, once for each way of writing them.
dedupe :: [Case] -> [Case]
dedupe = go []
  where
    go _ [] = []
    go seen (c : cs)
      | render c.root `elem` seen = go seen cs
      | otherwise = c : go (render c.root : seen) cs

-- | What a pair of contracts is made of: each kind of the list, with each,
-- joined by @RAND@ and by @ROR@, both orders.
pairsOf :: [Text] -> [Case]
pairsOf names = dedupe
  [ mkCase (a <> " " <> op <> " " <> b) (mk (con ta tb))
  | (a, ta) <- parts, (b, tb) <- parts, (op, con) <- [("RAND", FAnd), ("ROR", FOr)] ]
  where
    parts = [ k | k@(n, _) <- baseKinds, n `elem` names ]

-- | Three parts, @a op (b op c)@: the nightly enumeration's contracts.
triplesOf :: [Text] -> [Case]
triplesOf names = dedupe
  [ mkCase (a <> " " <> o1 <> " (" <> b <> " " <> o2 <> " " <> c <> ")") (mk (c1 ta (mk (c2 tb tc))))
  | (a, ta) <- parts, (b, tb) <- parts, (c, tc) <- parts, (o1, c1) <- ops, (o2, c2) <- ops ]
  where
    parts = [ k | k@(n, _) <- baseKinds, n `elem` names ]
    ops = [("RAND", FAnd), ("ROR", FOr)]

-- | Every contract of one kind the generator writes.
singlesAll :: [Case]
singlesAll = dedupe [ mkCase n t | (n, t) <- baseKinds <> groupGrid <> repeatKinds <> wrappedKinds <> nestKinds <> droppedKinds ]

data Scope = Ci | Full | Nightly
  deriving stock (Eq, Show)

-- | The kinds of the @ci@ scope: a duty, a refusal, a duty that keeps a
-- record, a duty beside a prohibition, and a barrier of two members that
-- blames when it fails.
ciKinds :: [Text]
ciKinds =
  [ "MUST", "REFUSE", "RECORD HENCE MUST", "MUST RAND SHANT"
  , "EVERY MUST ONCE ALL HAVE (2) LEST BREACH BY" ]

-- | The pair that the first commit of legalese/l4-ide#1278 (83af1e8d72) got
-- wrong: a prohibition group beside a barrier, in a choice. There, in three
-- calls with an empty one among them, the calls answered @FULFILLED@ where the
-- one run is in breach. The whole full scope finds it at that commit (it is
-- one contract, 112 cuts in the first pass); the pairs of 'ciKinds' do not
-- hold it, because they hold no prohibition group of @UPON EACH@. It is here so
-- that the scope that is in the gate is one that sees it, with lists of up to
-- three events (the fault's own cases are lists of two, in three calls).
-- Chosen after the fact, from what the full scope found at that commit;
-- assumed, not ruled.
ciRegression :: [Case]
ciRegression = [ c | c <- pairsOf [fork, barrier], c.label == fork <> " ROR " <> barrier ]
  where
    fork = "EVERY SHANT UPON EACH (2) LEST BREACH BY"
    barrier = "EVERY MUST ONCE ALL HAVE (2) LEST BREACH BY"

-- | The blocks of a scope.
blocksOf :: Scope -> [Block]
blocksOf = \ case
  Ci ->
    [ Block "pairs of the 5 kinds of ci" (pairsOf ciKinds) 2 2 [Tour, Late, Tied]
    , Block "the pair that 83af1e8d72 got wrong" ciRegression 3 2 [Tour, Late, Tied] ]
  Full ->
    [ Block "every contract of one part" singlesAll 3 2 [Tour, Late, Tied]
    , Block "pairs of the 13 core kinds, by RAND and ROR" (pairsOf coreKindNames) 3 2 [Tour, Late, Tied] ]
  Nightly ->
    [ Block "three parts of 12 kinds, by RAND and ROR" (triplesOf (take 12 coreKindNames)) 3 2 [Tour, Late, Tied] ]

blockText :: Block -> Text
blockText b = "  " <> b.blockName <> ": lists of up to " <> tshow b.blockMaxLen <> " events (the act no obligation takes only in lists of up to "
  <> tshow b.blockWrongTo <> "), instants by " <> tshow b.blockProfiles

-- ---------------------------------------------------------------------------
-- 2. The size of an enumeration

data Sizes = Sizes
  { szContracts :: Int
  , szJobs      :: Int
  , szRuns      :: Map.Map Text Int
  }

runKind :: Run -> Text
runKind = \ case
  RWhole        -> "one call over all the events"
  RPrefix _     -> "the first events alone (the state at a cut)"
  RCut p _      -> "law 1, " <> tshow p
  RVariant v    -> "law 2, " <> tshow v

sizesOf :: [Block] -> Sizes
sizesOf bs = foldl' addJob (Sizes (length (nubBy (\ x y -> x.label == y.label) (concatMap (.blockCases) bs))) 0 Map.empty) [ j | b <- bs, j <- jobsOf b ]
  where
    addJob s j =
      let m = Map.unionWith (+) s.szRuns (Map.fromListWith (+) [ (runKind r, 1) | r <- runsFor j.jobCase.root j.jobTimes ])
      in m `seq` s {szJobs = s.szJobs + 1, szRuns = m}

totalRuns :: Sizes -> Int
totalRuns s = sum (Map.elems s.szRuns)

sizesText :: Sizes -> [Text]
sizesText s =
  [ tshow s.szContracts <> " contracts, " <> tshow s.szJobs <> " lists of events with their instants, " <> tshow (totalRuns s) <> " runs:" ]
    <> [ "    " <> tshow n <> "  " <> k | (k, n) <- Map.toList s.szRuns ]

-- ---------------------------------------------------------------------------
-- 3. The text of a module

-- | The most directives a module holds: the type checker's time and a module's
-- memory both grow with it (phase A measured 0.5 GB at 3,000).
batchDirectives :: Int
batchDirectives = 1500

-- | Jobs, grouped so that a module's directives do not pass the limit.
chunksOf :: [Job] -> [[Job]]
chunksOf = go [] 0
  where
    go acc _ [] = [ reverse acc | not (null acc) ]
    go acc used (j : js)
      | not (null acc) && used + j.jobRuns > batchDirectives = reverse acc : go [j] j.jobRuns js
      | otherwise = go (j : acc) (used + j.jobRuns) js

-- | The roll of every @EVERY@ written backwards, in a contract's text.
reverseRolls :: Text -> Text
reverseRolls t = case Text.splitOn "(LIST " t of
  []         -> t
  (h : rest) -> Text.concat (h : [ "(LIST " <> back r | r <- rest ])
  where
    back r = let (items, rest') = Text.breakOn ")" r
             in Text.intercalate ", " (reverse (Text.splitOn ", " items)) <> rest'

-- | The sides of every @RAND@ swapped; the numbers, and so the parties, stay
-- with their nodes.
swapRand :: Node -> Node
swapRand (Node i f) = Node i case f of
  FDuty m w g h l        -> FDuty m w g (swapRand <$> h) (swapRand <$> l)
  FGroup m j k e r h l   -> FGroup m j k e r (swapRand <$> h) (swapRand <$> l)
  FAnd a b               -> FAnd (swapRand b) (swapRand a)
  FOr a b                -> FOr (swapRand a) (swapRand b)
  FTerm t                -> FTerm t
  FRecord rk k           -> FRecord rk (swapRand k)
  FIf c t e              -> FIf c (swapRand t) (swapRand e)
  FSelf r                -> FSelf r

-- | Whether every @RAND@ of a contract has the same text on both sides.
symmetric :: Node -> Bool
symmetric root = and [ render a == render b | Node _ (FAnd a b) <- descendants root ]

-- | A contract's text, as it is and as a law-2 change makes it (the contract's
-- own name still to be filled in).
textOf :: Maybe Variant -> Node -> Text
textOf v root = case v of
  Nothing           -> render root
  Just RollReversed -> reverseRolls (render root)
  Just SidesSwapped -> render (swapRand root)

variantSuffix :: Maybe Variant -> Text
variantSuffix = \ case
  Nothing           -> ""
  Just RollReversed -> "r"
  Just SidesSwapped -> "s"

-- | The rule of a contract, under the name given: a contract that calls itself
-- calls the rule it is in.
ruleText :: Text -> Maybe Variant -> Node -> [Text]
ruleText nm v root =
  [ "GIVEN n IS A NUMBER" | takesNumber root ]
    <> [ "GIVETH A DEONTIC Actor Action"
       , "`" <> nm <> "`" <> (if takesNumber root then " n" else "") <> " MEANS " <> Text.replace selfMark ("`" <> nm <> "`") (textOf v root)
       , "" ]

-- | What the directives run: the rule, applied to 1 if it takes a number.
baseOf :: Text -> Node -> Text
baseOf nm root = if takesNumber root then "(`" <> nm <> "` 1)" else "`" <> nm <> "`"

-- | The calls of a run: @EVALTRACE@ over each slice of the events, each call
-- starting at the given instant, a call on what the one before returned.
callsWith :: (Int -> Int -> Text) -> Text -> [Int] -> [Int] -> Text
callsWith slice base starts ends = foldl' step base (zip3 starts (0 : ends) ends)
  where
    step c (s, a, b) = "(EVALTRACE " <> c <> " " <> tshow s <> " " <> slice a b <> ")"

-- | A slice of the named list of events, by the module's own @takeEv@ and
-- @dropEv@. The prelude's @take@ and @drop@ would need the prelude imported
-- and evaluated with the module.
sliceNamed :: Text -> Int -> Int -> Int -> Text
sliceNamed ev n a b
  | a >= b           = "EMPTY"
  | a == 0 && b == n = ev
  | a == 0           = "(takeEv " <> tshow b <> " " <> ev <> ")"
  | b == n           = "(dropEv " <> tshow a <> " " <> ev <> ")"
  | otherwise        = "(takeEv " <> tshow (b - a) <> " (dropEv " <> tshow a <> " " <> ev <> "))"

-- | A slice of the events written out, so that a directive reads whole.
sliceLiteral :: [Ev] -> Int -> Int -> Text
sliceLiteral evs a b
  | a >= b    = "EMPTY"
  | otherwise = "(LIST " <> Text.intercalate ", " (map evText (take (b - a) (drop a evs))) <> ")"

-- | The two list functions of a module.
sliceFunctions :: [Text]
sliceFunctions =
  [ "GIVEN n IS A NUMBER"
  , "      xs IS A LIST OF EVENT Actor Action"
  , "GIVETH A LIST OF EVENT Actor Action"
  , "takeEv n xs MEANS"
  , "  IF n <= 0"
  , "    THEN EMPTY"
  , "    ELSE CONSIDER xs"
  , "         WHEN EMPTY THEN EMPTY"
  , "         WHEN y FOLLOWED BY ys THEN y FOLLOWED BY takeEv (n - 1) ys"
  , ""
  , "GIVEN n IS A NUMBER"
  , "      xs IS A LIST OF EVENT Actor Action"
  , "GIVETH A LIST OF EVENT Actor Action"
  , "dropEv n xs MEANS"
  , "  IF n <= 0"
  , "    THEN xs"
  , "    ELSE CONSIDER xs"
  , "         WHEN EMPTY THEN EMPTY"
  , "         WHEN y FOLLOWED BY ys THEN dropEv (n - 1) ys"
  , "" ]

-- | Which variant of the contract a run is of, where its calls end, and how
-- each starts.
shapeOf :: Job -> Run -> (Maybe Variant, [Int], [Int])
shapeOf j = \ case
  RWhole      -> (Nothing, [n], [0])
  RPrefix b   -> (Nothing, [b], [0])
  RCut p e    -> (Nothing, e, startsAt p j.jobTimes e)
  RVariant v  -> (Just v, [n], [0])
  where
    n = length j.jobSyms

variantsOf :: Case -> [Maybe Variant]
variantsOf c = [Nothing] <> [ Just RollReversed | hasRoll c.root ] <> [ Just SidesSwapped | hasRand c.root ]

-- | The module for a group of jobs, and what each of its directives is. One
-- rule for each contract (and one for each law-2 change of it), one named list
-- of events for each job, and the calls as slices of it.
moduleOf :: [Job] -> (Text, [Run])
moduleOf jobs = (Text.unlines (header <> sliceFunctions <> concatMap rulesOf labelled <> concat jobLines), concat whats)
  where
    labelled = zip [0 :: Int ..] (nubBy (\ a b -> a.label == b.label) [ j.jobCase | j <- jobs ])
    indexOf c = fromMaybe 0 (lookup c.label [ (d.label, k) | (k, d) <- labelled ])
    nameOf k v = ruleName k <> variantSuffix v
    rulesOf (k, c) = concat [ ruleText (nameOf k v) v c.root | v <- variantsOf c ]
    (jobLines, whats) = unzip (zipWith one [0 :: Int ..] jobs)
    one jx j =
      let c = j.jobCase
          k = indexOf c
          n = length j.jobSyms
          ev = "ev" <> tshow jx
          rs = runsFor c.root j.jobTimes
          defn =
            [ "GIVETH A LIST OF EVENT Actor Action"
            , ev <> " MEANS LIST " <> Text.intercalate ", " (map evText (jobEvents j))
            , "" ]
          directive r =
            let (v, ends, starts) = shapeOf j r
            in "#EVAL " <> callsWith (sliceNamed ev n) (baseOf (nameOf k v) c.root) starts ends
      in ((if n >= 1 then defn else []) <> map directive rs, rs)

-- ---------------------------------------------------------------------------
-- 4. What a run is reduced to

-- | A run's answer as C2 compares it: what is printed and serialised, and the
-- notes and the ledger.
type Answer = (Text, Text)

answerPair :: EvalDirectiveResult -> Answer
answerPair res = (answerOf res, sidesOf res)

-- | What a cut of law 1 came to: phase A's classes (and nothing else: the
-- second pass is classified as the first is).
data Class1
  = Agree                -- ^ the same answer, ledger and notes, and no barrier waited at an end of a call
  | Known C2Class        -- ^ phase A's class: 'SameWaiting' is an agreement, the others are not
  deriving stock (Eq, Show)

-- | The classes in the order of the table.
class1s :: [Class1]
class1s = Agree : map Known [minBound .. maxBound]

className :: Class1 -> Text
className = \ case
  Agree   -> "Agree"
  Known k -> tshow k

-- | Whether a cut is a difference at all.
differs :: Class1 -> Bool
differs = \ case
  Agree             -> False
  Known SameWaiting -> False
  Known _           -> True

-- | What a class is, and where its exception ends.
class1Note :: Class1 -> Text
class1Note = \ case
  Agree     -> ""
  Known k   -> case k of
    SameWaiting   -> "not a difference: a barrier waited at an end of a call (something happened to it after the cut), and the answers are the same"
    Loud          -> "an error where one run does not (until #1315 the error of #1266: must be 0)"
    LostSide      -> "listed exception (Strategy's ruling): the answer of a call that ends with an open ROR has to show the lost side while the other side can still fail at that instant; with no barrier waiting. Every case before #1315, at the ci scope, held a barrier on a side of the ROR that was armed and that nothing happened to after the cut; a lost side across a call where a group waited is a Silent class. None at all since #1315, which keeps the group across the call"
    RefuseInOr    -> "NORM-LOG-SPEC 6.1 card S1 condition (3), built (0 at the ci scope): the calls refuse where one run does not"
    SilentNoRor   -> "#1266, silent, no ROR in the contract (fixed by #1315: must be 0)"
    SilentWithRor -> "#1266, silent, an ROR in the contract; holds a lost side across a call where a group waited (fixed by #1315: must be 0)"
    LedgerDiffers -> "known, #1260 case 3, a RECORD, COMMIT or ATTEST on a side of an ROR in the contract: the answer is the same, the ledger or the notes differ (which side of an open ROR made a record: until #1342 the second call took a new number for the ROR, so when a side won the dropped side's record was not marked. It must be 0)"
    NoteOnly      -> "harmless, counted apart (Strategy's ruling): the answer is the same and only the note that an obligation was entered after its own deadline differs, an ROR with a REFUSE operand in the contract"
    Unexplained   -> "none of the above: a finding (the same answers with other notes or ledger, or a difference with a barrier armed that nothing happened to, are here)"

-- | A run's notes and ledger without the notes: the lines of the notes begin @NOTE: @.
withoutNotes :: Text -> Text
withoutNotes = Text.intercalate "\n" . filter (not . ("NOTE: " `Text.isPrefixOf`)) . Text.splitOn "\n"

-- | A call answered with an error or a refusal: the user is told.
isLoudAnswer :: Text -> Bool
isLoudAnswer t = "error: " `Text.isPrefixOf` t || isRefusal t

-- | The class of a cut: phase A's 'c2ClassOf', in both passes.
law1Class :: Node -> Bool -> Answer -> Answer -> Class1
law1Class root waits one cut = maybe Agree Known (c2ClassOf root waits one cut)

-- | How a changed contract compares with the contract.
data L2Class
  = L2Agree
  | L2Known1181     -- ^ differs, in a barrier whose members complete at one instant (legalese/l4-ide#1181)
  | L2Other
  deriving stock (Eq, Show)

l2Classes :: [L2Class]
l2Classes = [L2Agree, L2Known1181, L2Other]

l2Name :: L2Class -> Text
l2Name = \ case
  L2Agree        -> "agree"
  L2Known1181    -> "known1181"
  L2Other        -> "other"

-- | What a class of law 2 is.
l2Note :: L2Class -> Text
l2Note = \ case
  L2Agree        -> ""
  L2Known1181    -> "#1181 (fixed by #1315: must be 0): two members of a barrier complete at one instant, and the roll's order decides which is last"
  L2Other        -> "none of the above: a finding"

-- | What law 2 compares: the verdict, its two instants and its blamed parties
-- and deadlines, as law L1 of BreachClocksSpec compares them (a compound still
-- waiting prints its operands in written order, so two of those are only
-- 'still waiting'); an error as its text, and a refusal as "refused", not by
-- its text: no rule says which of two refusals is reported, and any two are
-- equal (Strategy's ruling, 2026-12-24).
l2Key :: EvalDirectiveResult -> Either Text BC.Verdict
l2Key res
  | isRefusal t = Left "refused"
  | isLoudAnswer t = Left t
  | otherwise = Right (settled (BC.verdictOf res))
  where
    t = answerOf res
    settled = \ case
      BC.Other x | "error: " `Text.isPrefixOf` x -> BC.Other x
      BC.Other _ -> BC.Other "still waiting"
      v          -> v

-- | Whether two members of one barrier act, on time, at one instant: what
-- legalese/l4-ide#1181 is about. Written the other way round, a roll puts a
-- different member last among those that complete at that instant.
barrierTie :: Node -> [Ev] -> Bool
barrierTie root evs = or
  [ length (nub [ p | Act p a t <- evs, a == i, p >= i, p < i + k, t == t0, t <= deadline i k each p ]) >= 2
  | Node i (FGroup _ j k each _ _ _) <- descendants root
  , j `elem` [Once, OnceWithin]
  , t0 <- nub [ t | Act _ a t <- evs, a == i ] ]
  where
    deadline i k each p = if each && k >= 2 then num (dur p) else num (dur i)

-- | A tally: what was counted, and the first few cases of each kind that is
-- worth reading, whole.
data Tally = Tally
  { counts   :: Map.Map Text Int
  , examples :: Map.Map Text [Text]
  }

exampleCap :: Int
exampleCap = 5

instance Semigroup Tally where
  Tally a b <> Tally a' b' = Tally (Map.unionWith (+) a a') (Map.unionWith (\ x y -> take exampleCap (x <> y)) b b')

instance Monoid Tally where
  mempty = Tally Map.empty Map.empty

bump :: Text -> Tally
bump k = Tally (Map.singleton k 1) Map.empty

bumpBy :: Text -> Int -> Tally
bumpBy k n = Tally (Map.singleton k n) Map.empty

addExample :: Text -> Text -> Tally
addExample k t = Tally Map.empty (Map.singleton k [t])

forceTally :: Tally -> Tally
forceTally t = Map.size t.counts `seq` foldl' (\ acc x -> acc + Text.length x) 0 (concat (Map.elems t.examples)) `seq` t

count :: Tally -> Text -> Int
count t k = Map.findWithDefault 0 k t.counts

-- | A hash of an identity, to be summed over a class: order does not matter.
fnv :: Text -> Int
fnv = fromIntegral . Text.foldl' (\ h c -> (h `xor` fromIntegral (ord c)) * 1099511628211) (14695981039346656037 :: Word64)

oneLine :: Text -> Text
oneLine = Text.replace "\n" " / "

-- | The text of a case of law 1, written whole so that it can be pasted into a
-- file and run: the declarations, the contract, the one run and the calls.
l1Snippet :: Text -> Job -> [Int] -> [Int] -> Answer -> Answer -> [Text]
l1Snippet note job e starts one cut =
  [ "-- " <> note ]
    <> header
    <> ruleText "c" Nothing c.root
    <> [ "-- the contract: " <> render c.root
       , "-- one run:"
       , "#EVAL " <> callsWith sliceIn (baseOf "c" c.root) [0] [n]
       , "-- one run answers: " <> oneLine (fst one)
       , "-- the same events in calls that end at " <> tshow e <> ", starting at " <> tshow starts <> ":"
       , "#EVAL " <> callsWith sliceIn (baseOf "c" c.root) starts e
       , "-- the calls answer: " <> oneLine (fst cut) ]
    <> [ "-- the notes and the ledger of the one run: " <> oneLine (snd one) | snd one /= snd cut ]
    <> [ "-- the notes and the ledger of the calls: " <> oneLine (snd cut) | snd one /= snd cut ]
    <> [ "" ]
  where
    c = job.jobCase
    n = length job.jobSyms
    sliceIn = sliceLiteral (jobEvents job)

-- | The text of a case of law 2.
l2Snippet :: Text -> Job -> Variant -> EvalDirectiveResult -> EvalDirectiveResult -> [Text]
l2Snippet note job v wholeRes res =
  [ "-- " <> note ]
    <> header
    <> ruleText "c" Nothing c.root
    <> ruleText ("c" <> variantSuffix (Just v)) (Just v) c.root
    <> [ "-- the contract: " <> render c.root
       , "#EVAL " <> callsWith sliceIn (baseOf "c" c.root) [0] [n]
       , "-- answers: " <> oneLine (answerOf wholeRes)
       , "-- the same contract with " <> (case v of RollReversed -> "every roll written backwards"; SidesSwapped -> "the sides of every RAND swapped") <> ":"
       , "#EVAL " <> callsWith sliceIn (baseOf ("c" <> variantSuffix (Just v)) c.root) [0] [n]
       , "-- answers: " <> oneLine (answerOf res)
       , "" ]
  where
    c = job.jobCase
    n = length job.jobSyms
    sliceIn = sliceLiteral (jobEvents job)

-- | Reduce the answers of one job.
reduceJob :: Job -> [(Run, (EvalDirectiveResult, [DeonticStep]))] -> Tally
reduceJob job rs = case [ x | (RWhole, x) <- rs ] of
  [] -> bump "jobs without a whole run"
  ((wholeRes, _) : _) ->
    let one = answerPair wholeRes
        -- a barrier waits at the end of the first b events if something happens to it after them
        waitMap = Map.fromList [ (b, waitsIn b res steps) | (RPrefix b, (res, steps)) <- rs ]
    in mconcat [ bump ("runs: " <> runKind r) | (r, _) <- rs ]
         <> bump "jobs"
         <> mconcat [ cutOne one waitMap p e res | (RCut p e, (res, _)) <- rs ]
         <> mconcat [ variantOne wholeRes v res | (RVariant v, (res, _)) <- rs ]
  where
    c = job.jobCase
    root = c.root
    evs = jobEvents job
    waitsIn b res steps = hasBarrier root && barrierWaits (classify (refusalOf res) steps root) (drop b evs)
    cutOne one waitMap p e res =
      let cut = answerPair res
          boundaries = nub (take (length e - 1) e)
          waits = or [ Map.findWithDefault False b waitMap | b <- boundaries ]
          cls = law1Class root waits one cut
          name = className cls
          key = "L1 " <> tshow p <> " " <> name
          loud = isLoudAnswer (fst cut)
          starts = startsAt p job.jobTimes e
          text = Text.unlines (l1Snippet ("law 1, " <> tshow p <> ", " <> name <> " (contract " <> c.label <> ", instants " <> tshow job.jobProfile <> ")") job e starts one cut)
          -- the identity of a cut holds its answer too, so that a cut whose answer changes within a class moves a line
          identity = c.label <> "|" <> Text.intercalate "," (map evText evs) <> "|" <> tshow p <> "|" <> tshow e <> "|" <> fst cut <> "\0" <> snd cut
          wrongFulfilled = fst cut == "FULFILLED" && fst one /= "FULFILLED"
          -- of the cuts that answer alike, those whose ledger differs, and those where only notes do
          ledgerDiffers = withoutNotes (snd one) /= withoutNotes (snd cut)
      in bump key
           <> (if cls == Known LedgerDiffers then bump (key <> if ledgerDiffers then " ledger" else " notes only") else mempty)
           <> (if differs cls then bump (key <> if loud then " loud" else " silent") else mempty)
           <> (if cls /= Agree
                 then bump ("G|" <> tshow p <> "|" <> name <> "|" <> c.label) <> bumpBy ("H|" <> tshow p <> "|" <> name <> "|" <> c.label) (fnv identity)
                 else mempty)
           <> (if differs cls then addExample key text else mempty)
           <> (if wrongFulfilled
                 then bump ("FULFILLED " <> tshow p) <> bump ("FULFILLED " <> tshow p <> " " <> name) <> bump ("F|" <> tshow p <> "|" <> c.label)
                        <> addExample ("FULFILLED " <> tshow p <> " " <> name) text
                 else mempty)
    variantOne wholeRes v res =
      let cls | l2Key wholeRes == l2Key res = L2Agree
              | v == RollReversed && barrierTie root evs = L2Known1181
              | otherwise = L2Other
          key = "L2 " <> tshow v <> " " <> l2Name cls
          loud = isLoudAnswer (answerOf res)
          text = Text.unlines (l2Snippet ("law 2, " <> tshow v <> ", " <> l2Name cls <> " (contract " <> c.label <> ", instants " <> tshow job.jobProfile <> ")") job v wholeRes res)
      in bump key
           <> (if cls /= L2Agree then bump (key <> if loud then " loud" else " silent") else mempty)
           <> (if cls /= L2Agree then addExample key text else mempty)
           <> (if cls /= L2Agree
                 then bump ("G|" <> tshow v <> "|" <> l2Name cls <> "|" <> c.label)
                        <> bumpBy ("H|" <> tshow v <> "|" <> l2Name cls <> "|" <> c.label) (fnv (c.label <> "|" <> Text.intercalate "," (map evText evs) <> "|" <> tshow v <> "|" <> answerOf res))
                 else mempty)

-- ---------------------------------------------------------------------------
-- 5. Running a scope

-- | Check one module, evaluate its directives, and reduce the answers; with
-- the CPU seconds the type checker took.
runChunk :: [Job] -> IO (Tally, Double)
runChunk jobs = do
  let (src, runs) = moduleOf jobs
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  c0 <- getCPUTime
  case checkWithImports (vfsFromList []) src of
    Left errs -> do
      expectationFailure ("a generated module does not type-check: " <> show (take 3 errs) <> "\n" <> Text.unpack (Text.unlines (take 16 (drop (length header) (Text.lines src)))))
      pure (mempty, 0)
    Right r -> do
      c1 <- r.tcdModule `seq` getCPUTime
      (_, results) <- execEvalModuleWithDeonticLog cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
      when (length results /= length runs) $
        expectationFailure ("expected " <> show (length runs) <> " answers, got " <> show (length results))
      -- reduced here and now: a module's answers hold their logs, and a tally
      -- of thunks would keep every module's alive
      t <- evaluate (forceTally (reduceAll jobs results))
      pure (t, fromIntegral (c1 - c0) / 1e12)

reduceAll :: [Job] -> [(EvalDirectiveResult, [DeonticStep])] -> Tally
reduceAll [] _ = mempty
reduceAll (j : js) rs =
  let runs = runsFor j.jobCase.root j.jobTimes
      (mine, rest) = splitAt (length runs) rs
  in reduceJob j (zip runs mine) <> reduceAll js rest

data Result = Result
  { tally :: Tally
  , wall  :: Double
  }

-- | Run the blocks of a scope, or the share of them @(i, N)@ names: the modules whose
-- position in the whole is @i@ modulo @N@. With a file, the run writes as it goes
-- (see "Shard files" below): a line after every module, and the totals at the end.
runScope :: [Block] -> Maybe (Int, Int) -> Maybe FilePath -> IO Result
runScope bs shard out = do
  let chunks = chunksOf (concatMap jobsOf bs)
      mine = [ ch | (ix, ch) <- zip [0 :: Int ..] chunks, maybe True (\ (i, m) -> ix `mod` m == i) shard ]
      who = fromMaybe (0, 1) shard
  t0 <- getCurrentTime
  ref <- newIORef mempty
  for_ out \ file -> writeFile file ""
  for_ (zip [1 :: Int ..] mine) \ (done, ch) -> do
    c0 <- getCPUTime
    (t, ck) <- runChunk ch
    c1 <- getCPUTime
    let t' = t <> bumpBy "modules" 1 <> bumpBy "check microseconds" (round (ck * 1e6)) <> bumpBy "cpu microseconds" (fromIntegral ((c1 - c0) `div` 1000000))
    for_ out \ file -> appendFile file (moduleLine who done (length mine) t')
    atomicModifyIORef' ref \ acc -> let acc' = forceTally (acc <> t') in acc' `seq` (acc', ())
  acc <- readIORef ref
  t1 <- getCurrentTime
  for_ out \ file -> appendFile file (totalLine who acc)
  pure Result {tally = acc, wall = realToFrac (diffUTCTime t1 t0)}

-- ---------------------------------------------------------------------------
-- 5b. Shard files, written as the run goes, and merged

-- | A kind of case that a run is held to: what is neither an agreement nor a
-- known class, and the cuts that answer @FULFILLED@ where the one run does not.
isFindingKey :: Text -> Bool
isFindingKey k = any (`Text.isInfixOf` k) ["Unexplained", " other"] || "FULFILLED " `Text.isPrefixOf` k

runsOf :: Tally -> Int
runsOf t = sum [ n | (k, n) <- Map.toList t.counts, "runs: " `Text.isPrefixOf` k ]

-- | The line a shard writes after a module: shard @i@ of @n@, the module (of
-- those the shard has), its runs, its counts by law, pass and class, and the first
-- three whole cases of each kind in 'isFindingKey'. One line, as @show@ writes it.
moduleLine :: (Int, Int) -> Int -> Int -> Tally -> String
moduleLine (i, n) done total t =
  show ("M" :: String, i, n, done, total, runsOf t, t.counts, [ (k, take 3 es) | (k, es) <- Map.toList t.examples, isFindingKey k ]) <> "\n"

-- | The last line of a shard's file: its totals. A file without it was stopped.
totalLine :: (Int, Int) -> Tally -> String
totalLine (i, n) t = show ("T" :: String, i, n, t.counts, t.examples) <> "\n"

-- | What is read back from one shard's file.
data ShardRead = ShardRead
  { srShard    :: Maybe (Int, Int)   -- ^ shard i of n, if any line said
  , srModules  :: Maybe (Int, Int)   -- ^ modules done, of those the shard has, as the last line said
  , srComplete :: Bool               -- ^ the totals line is there
  , srTally    :: Tally              -- ^ the totals, or the sum of the modules' lines
  }

readShard :: String -> ShardRead
readShard txt = case totals of
  ((i, n, c, e) : _) -> ShardRead (Just (i, n)) (Just (length mods, length mods)) True (Tally c e)
  [] -> ShardRead
    (case mods of { ((i, n, _, _, _, _) : _) -> Just (i, n); [] -> Nothing })
    (case reverse mods of { ((_, _, d, tot, _, _) : _) -> Just (d, tot); [] -> Nothing })
    False
    (mconcat [ Tally c (Map.fromList f) | (_, _, _, _, c, f) <- mods ])
  where
    ls = lines txt
    mods = [ (i, n, d, tot, c, f)
           | l <- ls, Just ("M" :: String, i, n, d, tot, _ :: Int, c, f) <- [readMaybe l :: Maybe (String, Int, Int, Int, Int, Int, Map.Map Text Int, [(Text, [Text])])] ]
    totals = [ (i, n, c, e)
             | l <- ls, Just ("T" :: String, i, n, c, e) <- [readMaybe l :: Maybe (String, Int, Int, Map.Map Text Int, Map.Map Text [Text])] ]

-- | The shards of a run, merged: what is there, and a line for each shard that
-- stopped and for each that has no file. A run with any such line is partial.
data Merged = Merged
  { mgTally   :: Tally
  , mgPartial :: [Text]
  }

mergeShards :: [(Int, String)] -> Merged
mergeShards files = Merged (mconcat [ r.srTally | (_, r) <- shards ]) (stopped <> missing)
  where
    shards = [ (ix, readShard txt) | (ix, txt) <- files ]
    stopped =
      [ "PARTIAL: shard " <> tshow ix <> case r.srModules of
          Just (d, tot) -> " stopped after module " <> tshow d <> " of " <> tshow tot
          Nothing       -> " stopped before its first module"
      | (ix, r) <- shards, not r.srComplete ]
    expected = [ n | (_, r) <- shards, Just (_, n) <- [r.srShard] ]
    missing = case expected of
      (n : _) | length files < n -> ["PARTIAL: " <> tshow (n - length files) <> " of the " <> tshow n <> " shards have no file"]
      _ -> []

scopeFromEnv :: IO Scope
scopeFromEnv = lookupEnv "L4_SMALL_SCOPE" >>= \ case
  Nothing        -> pure Ci
  Just "ci"      -> pure Ci
  Just "full"    -> pure Full
  Just "nightly" -> pure Nightly
  Just other     -> fail ("L4_SMALL_SCOPE is ci, full or nightly, not " <> other)

-- | @L4_SMALL_SHARD=i/N@: run the modules whose index is @i@ modulo @N@.
shardFromEnv :: IO (Maybe (Int, Int))
shardFromEnv = lookupEnv "L4_SMALL_SHARD" >>= \ case
  Nothing -> pure Nothing
  Just s  -> case Text.splitOn "/" (Text.pack s) of
    [a, b] | Just i <- readMaybe (Text.unpack a), Just m <- readMaybe (Text.unpack b), m > 0, i >= 0, i < m -> pure (Just (i, m))
    _ -> fail ("L4_SMALL_SHARD is i/N, as 0/6, not " <> s)

-- ---------------------------------------------------------------------------
-- 6. The table, the pins and the golden file

pad :: Int -> Text -> Text
pad n t = t <> Text.replicate (n - Text.length t) " "

padL :: Int -> Text -> Text
padL n t = Text.replicate (n - Text.length t) " " <> t

-- | The table of what the run found, by law and pass, with the known
-- exceptions apart, each in its own class.
tableText :: Tally -> [Text]
tableText t =
  [ "LAW 1: a run over xs ++ ys is the run over ys of what xs left (every cut; empty calls included)"
  , pad 24 "" <> Text.concat [ padL 34 (tshow p) | p <- passes ] <> "  what it is"
  , pad 24 "  runs of this law" <> Text.concat [ padL 34 (tshow (count t ("runs: law 1, " <> tshow p))) | p <- passes ] ]
    <> [ pad 24 ("  " <> className c) <> Text.concat [ padL 34 (cell p c) | p <- passes ] <> "  " <> class1Note c <> ledgerNote c | c <- class1s ]
    <> [ pad 24 "  FULFILLED, one run not" <> Text.concat [ padL 34 (tshow (count t ("FULFILLED " <> tshow p))) | p <- passes ] <> "  a cut answers FULFILLED where the one run answers otherwise"
       , ""
       , "LAW 2: the order of a roll, and of the sides of a RAND, decide nothing"
       , pad 24 "" <> Text.concat [ padL 34 (tshow v) | v <- variants ]
       , pad 24 "  runs of this law" <> Text.concat [ padL 34 (tshow (count t ("runs: law 2, " <> tshow v))) | v <- variants ] ]
    <> [ pad 24 ("  " <> l2Name c) <> Text.concat [ padL 34 (cell2 v c) | v <- variants ] <> "  " <> l2Note c | c <- l2Classes ]
  where
    ledgerNote c = case c of
      Known LedgerDiffers ->
        "; the ledger differs in " <> Text.intercalate " and " [ tshow (count t ("L1 " <> tshow p <> " LedgerDiffers ledger")) | p <- passes ]
          <> " cuts, only other notes in " <> Text.intercalate " and " [ tshow (count t ("L1 " <> tshow p <> " LedgerDiffers notes only")) | p <- passes ]
      _ -> ""
    cell p c =
      let k = "L1 " <> tshow p <> " " <> className c
          total = count t k
      in if differs c then tshow total <> " (" <> tshow (count t (k <> " loud")) <> " loud, " <> tshow (count t (k <> " silent")) <> " silent)" else tshow total
    cell2 v c =
      let k = "L2 " <> tshow v <> " " <> l2Name c
          total = count t k
      in if c /= L2Agree then tshow total <> " (" <> tshow (count t (k <> " loud")) <> " loud, " <> tshow (count t (k <> " silent")) <> " silent)" else tshow total

-- | The counts that are pinned, in order.
pinKeys :: [Text]
pinKeys =
  [ "L1 " <> tshow p <> " " <> className c | p <- passes, c <- class1s ]
    <> [ "FULFILLED " <> tshow p | p <- passes ]
    <> [ "L2 " <> tshow v <> " " <> l2Name c | v <- variants, c <- l2Classes ]

-- | The counts pinned for each scope, from runs on unstable at bf4c95cf1b (the
-- merge of #1315) with this module's commits, on 2026-12-24. The classes of #1266
-- ('Loud', 'SilentNoRor', 'SilentWithRor') are zero since #1315 (merged
-- 2026-12-24), and so is 'LostSide', a listed exception (Strategy's ruling) that
-- nothing reaches now that the call keeps the group; at the full scope so is the
-- 1181 class. 'LedgerDiffers' is #1260 case 3, which #1342 mended on 2026-12-25:
-- its cuts are now in 'Agree', or in 'SameWaiting' where a group waited. The 100 cuts
-- of it that #1342 left in each pass of the full scope, and the 350 of 'Unexplained',
-- were one run's note about a duty of a lost side, which the calls did not print:
-- #1337, mended on 2026-12-25 too.
-- 'RefuseInOr' is NORM-LOG-SPEC §6.1 card S1 condition (3), built in step C of S1's build (210 and 192 before it, 378 and 342 between steps A and C), and zero now at the ci scope.
pinsFor :: Scope -> Maybe [Int]
pinsFor = \ case
  Ci      -> Just
    -- law 1, AtLastEvent: Agree, SameWaiting, Loud, LostSide, RefuseInOr, SilentNoRor, SilentWithRor, LedgerDiffers, NoteOnly, Unexplained
    [ 26651, 9417, 0, 0, 0, 0, 0, 0, 0, 0
    -- law 1, AtNextEvent, in the same order
    , 15474, 8419, 0, 0, 0, 0, 0, 0, 0, 0
    -- a cut that answers FULFILLED where the one run does not, in each pass
    , 0, 0
    -- law 2, RollReversed then SidesSwapped: agree, known1181, other
    , 2138, 0, 0, 2592, 0, 0 ]
  -- from one run of the six shares of the full scope on the mend of #1337, on 2026-12-25, merged and checked
  -- against these with @L4_SMALL_MERGE@; the classes other than 'Agree', 'SameWaiting',
  -- 'LedgerDiffers' and 'Unexplained' are as on unstable at bf4c95cf1b (the merge of #1315), on 2026-12-24.
  Full    -> Just
    [ 1624050, 346936, 0, 0, 2995, 0, 0, 0, 288, 0
    , 1035967, 299388, 0, 0, 2652, 0, 0, 0, 288, 0
    , 0, 0
    , 124546, 0, 0, 62464, 0, 0 ]
  Nightly -> Nothing

-- | The golden file of the @ci@ scope: for each class of a cut (and each pass)
-- and each contract, the number of cuts and a hash of their identities
-- (contract, events, pass, where the calls end), one line each, sorted. A class
-- that gains or loses a case, or swaps one for another, shows in the diff as a
-- changed count or hash on the contract's line. When it is missing the first
-- run writes it and fails; to regenerate it after a change that is meant,
-- delete it, run the suite at the @ci@ scope, read the diff in git, and commit.
goldenFile :: FilePath
goldenFile = "test/golden/small-scope-c1.txt"

goldenLines :: Tally -> [Text]
goldenLines t = sort
  [ Text.intercalate "\t" [cls, pass, label, tshow n, tshow (count t ("H|" <> pass <> "|" <> cls <> "|" <> label))]
  | (k, n) <- Map.toList t.counts
  , Just rest <- [Text.stripPrefix "G|" k]
  , [pass, cls, label] <- [Text.splitOn "|" rest] ]

checkGolden :: [Text] -> IO ()
checkGolden actual = do
  -- cabal runs the suite in the package's directory; a run from the repository's root finds it too
  inPackage <- doesDirectoryExist "test"
  let path = if inPackage then goldenFile else "jl4-core/" <> goldenFile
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
          [ path <> " differs: " <> show (length expected) <> " lines there, " <> show (length actual) <> " now"
          , "in the file and not now (first 8):" ] <> map Text.unpack (take 8 (expected \\ actual))
          <> ["now and not in the file (first 8):"] <> map Text.unpack (take 8 (actual \\ expected))
          <> ["to take the new cases as meant: delete the file, run the suite at the ci scope, and commit what it writes"]

-- ---------------------------------------------------------------------------
-- 7. The specification

-- | Whether every party and action a contract names is one the module declares.
fitsHeader :: Case -> Bool
fitsHeader c = needed < nameCount
  where
    needed = maximum (0 : [ i + k + 1 | Node i f <- descendants c.root, let k = case f of FGroup _ _ m _ _ _ _ -> m; _ -> 1 ])

spec :: Spec
spec = describe "the exhaustive small run (phase B): law 1 over every short list and every cut, and law 2" do
  scope <- runIO scopeFromEnv
  shard <- runIO shardFromEnv
  merge <- runIO (lookupEnv "L4_SMALL_MERGE")
  out <- runIO (lookupEnv "L4_SMALL_OUT")
  sizeOnly <- runIO (isJust <$> lookupEnv "L4_SMALL_SIZE_ONLY")
  allTimes <- runIO (isJust <$> lookupEnv "L4_SMALL_ALL_TIMES")
  only <- runIO (lookupEnv "L4_SMALL_ONLY")
  profiles <- runIO (lookupEnv "L4_SMALL_PROFILES")
  let named = [("Tour", Tour), ("Late", Late), ("Tied", Tied), ("Zero", Zero), ("Weak", Weak)]
      override b = case profiles of
        Just ns -> b {blockProfiles = [ pr | n <- Text.splitOn "," (Text.pack ns), Just pr <- [lookup (Text.unpack n) named] ]}
        Nothing -> b
      keep c = maybe True (\ names -> any (`Text.isInfixOf` c.label) (filter (not . Text.null) (Text.splitOn "|" (Text.pack names)))) only
      blocks = [ (if allTimes then b {blockProfiles = [Weak]} else override b) {blockCases = filter keep b.blockCases} | b <- blocksOf scope ]
  for_ [("RAND", 1), ("ROR", 0)] \ (op, noted) -> it ("has the notes the CLI prints, the same in one run and in its cuts, for a duty entered after its own deadline: " <> show noted <> " on a side of " <> Text.unpack op) do
    -- The notes of a run are real, not the harness's: MUST a7, armed at 3 by the second member, is entered
    -- after its own deadline, and beside a RAND every run says so. Beside an ROR that has another side open
    -- the side it is on is lost, and dropped, and no run says so: until #1337 the one run and the cut after
    -- one member did, and the cut after the two members, at 3, did not. It is run here under the CLI's trace
    -- policy and without the deontic log, as the CLI runs it.
    let arm = "EVERY MUST UPON EACH (2) HENCE MUST OF THE ARMING LEST BREACH BY"
        c = case [ x | x <- pairsOf [arm], x.label == arm <> " " <> op <> " " <> arm ] of { (x : _) -> x; [] -> error "no such pair" }
        times = [2, 3, 4]
        job = Job c [SAct 5 5, SAct 6 5, SAct 1 1] times Tour (length (runsFor c.root times))
        runsOfJob = runsFor c.root times
        wanted = [ (what, k) | (k, r) <- zip [0 :: Int ..] runsOfJob, Just what <- [case r of { RWhole -> Just ("one run" :: String); RCut AtLastEvent [1, 3] -> Just "cut after one event"; RCut AtLastEvent [2, 3] -> Just "cut after two"; _ -> Nothing }] ]
    cfg <- resolveEvalConfig (Just fixedNow) cliDefaultPolicy
    let (src, _) = moduleOf [job]
    case checkWithImports (vfsFromList []) src of
      Left errs -> expectationFailure (show (take 2 errs))
      Right r -> do
        (_, results) <- execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
        [ (what, length (results !! k).notes) | (what, k) <- wanted ] `shouldBe` [("one run", noted), ("cut after one event", noted), ("cut after two", noted)]
        all ("MUST a7, was entered at 3, after its own deadline of 2" `Text.isInfixOf`) (concat [ (results !! k).notes | (_, k) <- wanted ]) `shouldBe` True
        -- and the same run as 'runChunk' runs its modules, which has to keep them where the classes look
        cfg' <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
        (_, logged) <- execEvalModuleWithDeonticLog cfg' r.tcdEntityInfo emptyEnvironment r.tcdModule
        [ res.notes | (res, _) <- logged ] `shouldBe` [ res.notes | res <- results ]
        [ "NOTE: " `Text.isInfixOf` sidesOf (fst (logged !! k)) | (_, k) <- wanted ] `shouldBe` map (const (noted > 0)) wanted
  it "(the control: a cut that stops with an error, or answers something else across a barrier that waited, is still told from an agreement)" \ _ -> do
    let barrier = "EVERY MUST ONCE ALL HAVE (2) LEST BREACH BY"
        pairOf label = [ c | c <- pairsOf ["MUST", barrier], c.label == label ]
        oneRun = ("FULFILLED", "")
    case (pairOf (barrier <> " RAND MUST"), pairOf ("MUST ROR " <> barrier)) of
      ([noRor], [withRor]) -> do
        -- an error where one run answers (the error of #1266 was one), and an answer that is wrong without an error
        c2ClassOf noRor.root True oneRun ("error: the calls stopped", "") `shouldBe` Just Loud
        -- two different errors are no case of an error where one run answers
        c2ClassOf noRor.root True ("error: x", "") ("error: y", "") `shouldBe` Just SilentNoRor
        c2ClassOf noRor.root True oneRun ("DEONTIC BREACHED: P0", "") `shouldBe` Just SilentNoRor
        c2ClassOf withRor.root True oneRun ("DEONTIC BREACHED: P0", "") `shouldBe` Just SilentWithRor
        -- the same answers across a barrier that waited are no difference, and nothing waiting is nothing
        c2ClassOf noRor.root True oneRun oneRun `shouldBe` Just SameWaiting
        c2ClassOf noRor.root False oneRun oneRun `shouldBe` Nothing
      (xs, ys) -> expectationFailure ("expected one contract of each kind, got " <> show (length xs, length ys))
  it "writes the changed contracts of law 2 differently, and undoes each change" do
    let cs = singlesAll <> pairsOf coreKindNames
        rolled = [ c | c <- cs, hasRoll c.root ]
        randed = [ c | c <- cs, hasRand c.root ]
    length rolled `shouldSatisfy` (> 0)
    length randed `shouldSatisfy` (> 0)
    [ c.label | c <- rolled, reverseRolls (reverseRolls (render c.root)) /= render c.root ] `shouldBe` []
    [ c.label | c <- rolled, reverseRolls (render c.root) == render c.root ] `shouldBe` []
    [ c.label | c <- randed, render (swapRand (swapRand c.root)) /= render c.root ] `shouldBe` []
    -- a RAND whose two sides are written the same is the same swapped; any other is not
    [ c.label | c <- randed, render (swapRand c.root) == render c.root, not (symmetric c.root) ] `shouldBe` []
  it "names no party or action the module does not declare" do
    [ c.label | c <- concatMap (.blockCases) (blocksOf Ci <> blocksOf Full), not (fitsHeader c) ] `shouldBe` []
  it "has the pair 83af1e8d72 got wrong in the ci scope, with a list of three events and a call for each event" do
    -- the whole text, so that a rename cannot make this vacuous
    map (render . (.root)) ciRegression `shouldBe`
      [ "((EVERY p IN (LIST P1, P2) SHANT a1 WITHIN 5 UPON EACH HENCE FULFILLED LEST (BREACH BY P4)) ROR (EVERY p IN (LIST P5, P6) MUST a5 WITHIN 3 ONCE ALL HAVE HENCE FULFILLED LEST (BREACH BY P8)))" ]
    let blk = [ b | b <- blocksOf Ci, not (null b.blockCases), all (\ c -> c.label `elem` map (.label) ciRegression) b.blockCases ]
        isCallPerEvent = \ case
          RCut AtLastEvent [1, 2, 3] -> True
          _                          -> False
    length blk `shouldBe` 1
    [ () | b <- blk, j <- jobsOf b, length j.jobSyms == 3, any isCallPerEvent (runsFor j.jobCase.root j.jobTimes) ] `shouldSatisfy` (not . null)
  it "has, for every barrier of two members in the ci scope, a list in which they act on time at two instants, in two calls" do
    -- the core case of a barrier that carries its join from one call to the next: a member
    -- acts, the call ends, and the other acts on time at a later instant
    let barriers = [ (c, i, each) | b <- blocksOf Ci, c <- b.blockCases, Node i (FGroup _ j 2 each _ _ _) <- descendants c.root, j `elem` [Once, OnceWithin] ]
        core i each j = or
          [ t1 < t2 && t1 <= deadline p1 && t2 <= deadline p2
          | k <- [1 .. length evs - 1]
          , Act p1 a1 t1 <- take k evs, a1 == i
          , Act p2 a2 t2 <- drop k evs, a2 == i, p2 /= p1 ]
          where
            evs = jobEvents j
            deadline p = if each then num (dur p) else num (dur i)
        missing = [ c.label | (c, i, each) <- barriers, not (any (core i each) [ j | b <- blocksOf Ci, j <- jobsOf b {blockCases = [c]} ]) ]
    length barriers `shouldSatisfy` (> 0)
    missing `shouldBe` []
  it "merges shard files that are whole, and one that was cut off, and one that is missing" do
    let c k n = Tally (Map.fromList [(k, n)]) Map.empty
        m1 = c "runs: x" 3 <> c "L1 AtLastEvent Loud" 2
        m2 = c "runs: x" 5
        whole0 = moduleLine (0, 2) 1 2 m1 <> moduleLine (0, 2) 2 2 m2 <> totalLine (0, 2) (m1 <> m2)
        s1m1 = c "runs: x" 7 <> addExample "L1 AtLastEvent Unexplained" "a whole case" <> addExample "L1 AtLastEvent Loud" "not a finding"
        -- shard 1 stopped after its first module of three, in the middle of writing the next line
        cut1 = moduleLine (1, 2) 1 3 s1m1 <> "(\"M\",1,2,2,3,"
        whole1 = moduleLine (1, 2) 1 1 s1m1 <> totalLine (1, 2) s1m1
        cutMerged = mergeShards [(0, whole0), (1, cut1)]
    count cutMerged.mgTally "runs: x" `shouldBe` 15
    count cutMerged.mgTally "L1 AtLastEvent Loud" `shouldBe` 2
    cutMerged.mgPartial `shouldBe` ["PARTIAL: shard 1 stopped after module 1 of 3"]
    -- the first three whole cases of a finding come with the line, the other cases do not
    cutMerged.mgTally.examples `shouldBe` Map.fromList [("L1 AtLastEvent Unexplained", ["a whole case"])]
    let wholeMerged = mergeShards [(0, whole0), (1, whole1)]
    wholeMerged.mgPartial `shouldBe` []
    count wholeMerged.mgTally "runs: x" `shouldBe` 15
    -- the totals are the file's own: its module lines are not counted twice
    wholeMerged.mgTally.examples `shouldBe` s1m1.examples
    (mergeShards [(0, whole0)]).mgPartial `shouldBe` ["PARTIAL: 1 of the 2 shards have no file"]
    (mergeShards [(0, whole0), (1, "")]).mgPartial `shouldBe` ["PARTIAL: shard 1 stopped before its first module"]
    -- a totals line cut short is no totals line: the shard stopped as it was writing them
    let shortTotals = moduleLine (1, 2) 1 1 s1m1 <> take 25 (totalLine (1, 2) s1m1)
        shortMerged = mergeShards [(0, whole0), (1, shortTotals)]
    shortMerged.mgPartial `shouldBe` ["PARTIAL: shard 1 stopped after module 1 of 1"]
    count shortMerged.mgTally "runs: x" `shouldBe` 15
  case (merge, scope) of
    (Just dir, _) -> it "merges the shards of a run and prints the table" do
      names <- sort . filter ("shard-" `isPrefixOf`) <$> listDirectory dir
      files <- forM names \ f -> (\ txt -> (fromMaybe 0 (readMaybe (takeWhile isDigit (drop 6 f))), Text.unpack txt)) <$> Text.readFile (dir <> "/" <> f)
      let merged = mergeShards files
      for_ merged.mgPartial Text.putStrLn
      report scope blocks merged.mgTally Nothing
      -- the identities of the run by class and contract, to be diffed with another run's (not every identity:
      -- a count and the sum of the hashes of each class and contract)
      Text.writeFile (dir <> "/identities.txt") (Text.unlines (goldenLines merged.mgTally))
      if null merged.mgPartial
        -- the merged shares are the whole scope: pinned as a whole run is
        then forM_ (pinsFor scope) \ pins -> do
          [ count merged.mgTally k | k <- pinKeys ] `shouldBe` pins
          count merged.mgTally "FULFILLED AtLastEvent" `shouldBe` 0
        else Text.putStrLn "the pins are not checked: a partial run cannot pin"
    (Nothing, _) | scope == Nightly || sizeOnly -> it "states the size of the enumeration, and does not run it" do
      for_ blocks \ b -> do
        Text.putStrLn (blockText b)
        for_ (sizesText (sizesOf [b])) Text.putStrLn
      Text.putStrLn "all:"
      for_ (sizesText (sizesOf blocks)) Text.putStrLn
    (Nothing, _) -> beforeAll (runScope blocks shard out) do
      it "prints the table" \ r -> do
        report scope blocks r.tally (Just r)
      it "reaches a barrier that waits at an end of a call, and at least one such cut answers as the one run (#1266, fixed by #1315)" \ r ->
        unless (isJust shard) $
          count r.tally "L1 AtLastEvent SameWaiting" `shouldSatisfy` (> 0)
      it "(the control: law 2's comparison tells a breach from a fulfilment, one blamed party from another, a refusal from a verdict and from an error, and takes two refusals as equal)" \ _ -> do
        let rule name body = [ "GIVETH A DEONTIC Actor Action", name <> " MEANS " <> body ]
            src = Text.unlines $
              [ "DECLARE Actor IS ONE OF P0, P1", "DECLARE Action IS ONE OF a0, a1", "" ]
                <> rule "x" "(PARTY P0 MUST a0 WITHIN 2)" <> rule "y" "(PARTY P1 MUST a1 WITHIN 2)"
                <> rule "r1" "REFUSE \"one\"" <> rule "r2" "REFUSE \"two\""
                <> rule "e" "(PARTY P0 MUST a0 PROVIDED (1 DIVIDED BY 0) GREATER THAN 0 WITHIN 2)"
                <> [ "#EVAL (EVALTRACE x 0 (LIST (WAITUNTIL 5)))", "#EVAL (EVALTRACE x 0 (LIST (EVENT P0 a0 1)))", "#EVAL (EVALTRACE y 0 (LIST (WAITUNTIL 5)))"
                   , "#EVAL (EVALTRACE r1 0 EMPTY)", "#EVAL (EVALTRACE r2 0 EMPTY)", "#EVAL (EVALTRACE e 0 (LIST (EVENT P0 a0 1)))" ]
        cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
        case checkWithImports (vfsFromList []) src of
          Left errs -> expectationFailure (show errs)
          Right c -> do
            (_, results) <- execEvalModuleWithEnv cfg c.tcdEntityInfo emptyEnvironment c.tcdModule
            case results of
              [breachByP0, fulfilled, breachByP1, refused1, refused2, errored] -> do
                ("error: " `Text.isPrefixOf` answerOf errored) `shouldBe` True
                isRefusal (answerOf refused1) `shouldBe` True
                l2Key breachByP0 `shouldNotBe` l2Key fulfilled
                l2Key breachByP0 `shouldNotBe` l2Key breachByP1
                -- a refusal is no verdict, and no error; any two refusals are equal
                l2Key refused1 `shouldNotBe` l2Key fulfilled
                l2Key refused1 `shouldNotBe` l2Key breachByP0
                l2Key refused1 `shouldNotBe` l2Key errored
                l2Key refused1 `shouldBe` l2Key refused2
              keys -> expectationFailure ("expected six answers, got " <> show (length keys))
      it "holds every class to its count, and a cut that answers FULFILLED where one run does not to none in the first pass" \ r ->
        unless (isJust shard) $
          forM_ (pinsFor scope) \ pins -> do
            [ count r.tally k | k <- pinKeys ] `shouldBe` pins
            count r.tally "FULFILLED AtLastEvent" `shouldBe` 0
      it "lists the cases of each class, as the golden file does" \ r ->
        unless (isJust shard) $ case scope of
          Ci      -> checkGolden (goldenLines r.tally)
          Full    -> pendingWith "the golden file is of the ci scope; the counts are pinned for full"
          Nightly -> pure ()
  where
    report scope bs t mr = do
      let sizes = sizesOf bs
          ran = sum [ n | (k, n) <- Map.toList t.counts, "runs: " `Text.isPrefixOf` k ]
          cpuS = fromIntegral (count t "cpu microseconds") / 1e6 :: Double
          ckS = fromIntegral (count t "check microseconds") / 1e6 :: Double
      Text.putStrLn ""
      Text.putStrLn ("the exhaustive small run, scope " <> tshow scope)
      for_ bs (Text.putStrLn . blockText)
      for_ (sizesText sizes) Text.putStrLn
      Text.putStrLn ("modules: " <> tshow (count t "modules") <> " of up to " <> tshow batchDirectives <> " directives; runs made: " <> tshow ran)
      for_ (tableText t) Text.putStrLn
      -- the cuts that answer FULFILLED where the one run does not, by contract
      forM_ passes \ p -> do
        let rows = sortOn (negate . fst) [ (n, label) | (k, n) <- Map.toList t.counts, Just label <- [Text.stripPrefix ("F|" <> tshow p <> "|") k] ]
        unless (null rows) $ do
          Text.putStrLn ("FULFILLED where the one run does not, " <> tshow p <> ", by contract (" <> tshow (length rows) <> " contracts), the first 20")
          for_ (take 20 rows) \ (n, label) -> Text.putStrLn ("  " <> padL 8 (tshow n) <> "  " <> label)
      Text.putStrLn ("rate: " <> tshow ran <> " runs in " <> tshow cpuS <> " CPU s, of which " <> tshow ckS <> " type-checking: "
        <> tshow (fromIntegral ran / max 0.001 cpuS :: Double) <> " runs per CPU second" <> maybe "" (\ r -> "; " <> tshow r.wall <> " s wall") (mr :: Maybe Result))
      Text.putStrLn ""
      -- the cases whole: five of a finding (what is not a known exception), one of the rest
      forM_ (Map.toList t.examples) \ (k, es) -> do
        let finding = any (`Text.isInfixOf` k) ["Unexplained", "other", "FULFILLED"]
            shown = if finding then es else take 1 es
        Text.putStrLn ("=== " <> k <> ": " <> tshow (length shown) <> " shown of " <> tshow (count t k))
        for_ shown Text.putStrLn
