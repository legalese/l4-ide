{-# LANGUAGE StrictData #-}
-- | PHASE B of the exhaustive small run: every contract of one part and of two,
-- every list of up to three events over the contract's own parties and
-- actions, every cut of the list into calls, and two laws over all of them.
-- Phase A ("GeneratorCoverageSpec") says what the generator covers; this
-- module runs what it writes.
--
-- == The laws
--
--   * /Law 1/ (legalese/l4-ide#1273 and #1260): a run over @xs ++ ys@ is the run
--     over @ys@ of what @xs@ left, for every contract, every list, every cut,
--     empty calls and later starts included. Equality is everything printed
--     and serialised, and the notes and the ledger (phase A's 'answerOf' and
--     'sidesOf'). It is checked in two passes: a later call starts at the
--     instant of the last event before it ('AtLastEvent', what the manual
--     asks for), and as late as it can, at the instant of its own first event
--     ('AtNextEvent').
--   * /Law 2/ (new): the order of a roll, and of the sides of a @RAND@, decide
--     nothing. The same contract with the roll of every @EVERY@ written
--     backwards, and, separately, with the sides of every @RAND@ swapped, gives
--     the same verdict, the same two instants (effective and observed) and the
--     same blamed parties and deadlines, compared as law L1 of
--     "BreachClocksSpec" compares them: a compound still waiting prints its
--     operands in written order, so two residuals are compared only as
--     "still waiting".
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
-- contract's text names, and the instant after each, by order and ties and
-- not by number. Two of the weakly increasing assignments are run
-- ('Tour' and 'Tied'), not every one: all of them is a factor of 10 to 30 more
-- runs than any scope can afford ('Weak'; @L4_SMALL_ALL_TIMES=1
-- L4_SMALL_SIZE_ONLY=1@ counts it). Cuts: into two at every place, the end
-- included (the second call empty) and the start (the first call empty), and
-- into three at every pair of places, empty calls included; for a list of
-- three events a call for every event is among them.
--
-- == How a cut is classified
--
-- Phase A's 'c2ClassOf' puts every cut in the class phase A's C2 puts it in,
-- so that a known exception has one name in both modules ('Loud',
-- 'LostSide', 'RefuseInOr', 'SilentNoRor', 'SilentWithRor', 'LedgerDiffers',
-- 'NoteOnly', 'Unexplained', and 'SameWaiting', which is no difference). One class is
-- added for the second pass, 'LateStart': the cut's answer is neither the one
-- run's nor the answer of the same cut with the calls started at the last
-- event, so the start is all that the two runs of the cut differ in. A
-- barrier waiting at an end of a call is told as phase A tells it, from the
-- deontic log of the first events run alone ('barrierWaits', 'classify').
-- Each class is counted loud (the calls stop with an error or a refusal) and
-- silent (they answer), and a cut that answers @FULFILLED@ where the one run
-- does not is counted apart, by class and pass.
--
-- In law 2, a difference of a roll's order in a barrier whose members complete
-- at one instant is told from any other by what it is ('barrierTie'): two
-- members of one barrier act on time at one instant. Two refusals are equal,
-- whatever they say: that is Strategy's ruling (2026-12-24), and not this
-- module's. No rule says which of two refusals is reported, so law 2 compares a
-- refusal as "refused" and not by its text ('l2Key').
--
-- == Pins and the golden file
--
-- Every count of every class is pinned for the @ci@ scope ('pinsFor'), and a
-- cut that answers @FULFILLED@ where the one run does not is pinned at none
-- in the first pass. PR 3b must bring the classes of #1266 ('Loud',
-- 'SilentNoRor', 'SilentWithRor') to zero, and these pins then fail, which is
-- the signal to delete them. 'LostSide' is not one of them (Strategy's ruling,
-- 2026-12-24: the answer of a call that ends there has to show the lost side
-- while the other side can still fail at that instant, and PR 3b does not
-- change it), and 'LedgerDiffers' is legalese/l4-ide#1260 case 3. The golden file ('goldenFile') holds, for each class and pass and contract, the
-- number of cuts and a hash of their identities, so that a change in what a
-- class holds is a visible diff.
--
-- == Scopes and what they cost
--
-- @L4_SMALL_SCOPE@ is @ci@ (the default, a few tens of thousands of runs, in
-- the gate: the pairs of 5 kinds with lists of up to two events, and one pair
-- with lists of up to three, 'ciRegression'), @full@ (every contract the generator writes of one part, and the
-- pairs of its 13 core kinds) or @nightly@ (three parts of 12 kinds: only its
-- size is stated, and it is not run). The type checker is most of the time.
-- A module holds up to 1,500 directives, the events of a run are given by one
-- named list per run and @take@/@drop@ slices of it, and every run is in
-- process. @L4_SMALL_SIZE_ONLY=1@ states a scope's size and runs nothing, and
-- @L4_SMALL_ONLY=a|b@ keeps only the contracts whose label holds @a@ or @b@
-- (labels hold commas, so the separator is a bar)
-- (a way to read a class again, whole).
-- The @full@ scope is meant to run as several processes of the test program,
-- each of them one share (@L4_SMALL_SHARD=i/N@, @L4_SMALL_OUT=file@), and the
-- shares are merged and the table printed with @L4_SMALL_MERGE=dir@. A share
-- writes its file as it goes: after every module one line with its counts and
-- the first three whole cases of what is neither an agreement nor a known class,
-- and at the end its totals. A file with no totals is a share that was stopped;
-- the merge sums what is there, says @PARTIAL: shard i stopped after module m of
-- M@, and does not check the pins.
module SmallScopeSpec (spec) where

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
import L4.EvaluateLazy (EvalDirectiveResult, execEvalModuleWithDeonticLog, execEvalModuleWithEnv, resolveEvalConfig)
import L4.EvaluateLazy.DeonticStep (DeonticStep)
import L4.EvaluateLazy.Machine (emptyEnvironment)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.TracePolicy (apiDefaultPolicy)

import qualified BreachClocksSpec as BC
import GeneratorCoverageSpec
  ( Anch (..), C2Class (..), Case (..), Ev (..), Form (..), GJoin (..), Guard (..), Node (..), Win (..)
  , actors, answerOf, barrierWaits, baseKinds, c2ClassOf, classify, coreKindNames, descendants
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
      FGroup _ j k each _ _ _ ->
        (if each && k >= 2 then [ num (dur (i + m)) | m <- [0 .. k - 1] ] else [num (dur i)]) <> joinOf i j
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
-- contract, and the instant after it, in order. An act on a grid point is
-- early, on the deadline, or just late.
instantsOf :: Node -> [Int]
instantsOf root = sort (nub (0 : concat [ [d, d + 1] | d <- deadlinesOf root ]))

-- | How a list of @n@ events is given its instants. Each is a weakly
-- increasing run along the grid ('instantsOf'), by order and ties, not by
-- number.
--
--   * 'Tour': strictly later each time, one grid point further on for each
--     event, starting at the first deadline: an act on the deadline, one just
--     late, one on the next deadline; at the last grid point the run stays
--     there, tied.
--   * 'Tied': every event at the first deadline, one tie across the whole list
--     (and so across every cut, and at every call's start).
--   * 'Weak': every weakly increasing assignment from the grid. No scope runs
--     it (it is a factor of 10 to 30 more runs than any scope allows);
--     @L4_SMALL_ALL_TIMES=1 L4_SMALL_SIZE_ONLY=1@ counts it.
data Profile = Tour | Tied | Weak
  deriving stock (Eq, Show)

timesFor :: Profile -> Int -> [Int] -> [[Int]]
timesFor p n is = case p of
  Tour -> [[ at (1 + k) | k <- [0 .. n - 1] ]]
  Tied -> [replicate n (at 1)]
  Weak -> weakly n is
  where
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
  , let is = instantsOf c.root
  , syms <- symLists b.blockMaxLen b.blockWrongTo (symbolsOf c.root)
  , (prof, ts) <- nubBy (\ x y -> snd x == snd y) [ (p, t) | p <- b.blockProfiles, t <- timesFor p (length syms) is ] ]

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
-- one run is in breach. The full scope finds it (it is one contract of the
-- barriers beside a choice, 112 cuts of 4,180 in the first pass), and the
-- pairs of 'ciKinds' with lists of up to two events do not; it is here, with
-- lists of up to three events, so that the scope that is in the gate is one
-- that sees it. Chosen after the fact, from what the full scope found at that
-- commit; assumed, not ruled.
ciRegression :: [Case]
ciRegression = [ c | c <- pairsOf [fork, barrier], c.label == fork <> " ROR " <> barrier ]
  where
    fork = "EVERY SHANT UPON EACH (2) LEST BREACH BY"
    barrier = "EVERY MUST ONCE ALL HAVE (2) LEST BREACH BY"

-- | The blocks of a scope.
blocksOf :: Scope -> [Block]
blocksOf = \ case
  Ci ->
    [ Block "pairs of the 5 kinds of ci" (pairsOf ciKinds) 2 2 [Tour, Tied]
    , Block "the pair that 83af1e8d72 got wrong" ciRegression 3 2 [Tour, Tied] ]
  Full ->
    [ Block "every contract of one part" singlesAll 3 2 [Tour, Tied]
    , Block "pairs of the 13 core kinds, by RAND and ROR" (pairsOf coreKindNames) 3 2 [Tour, Tied] ]
  Nightly ->
    [ Block "three parts of 12 kinds, by RAND and ROR" (triplesOf (take 12 coreKindNames)) 3 2 [Tour, Tied] ]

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

-- | What a cut of law 1 came to: phase A's classes, and one more for the
-- second pass.
data Class1
  = Agree                -- ^ the same answer, ledger and notes, and no barrier waited at an end of a call
  | Known C2Class        -- ^ phase A's class: 'SameWaiting' is an agreement, the others are not
  | LateStart            -- ^ the second pass only: the answer depends on when a later call starts
  deriving stock (Eq, Show)

-- | The classes in the order of the table.
class1s :: [Class1]
class1s = [Agree] <> [ Known k | k <- [minBound .. maxBound], k /= Unexplained ] <> [LateStart, Known Unexplained]

className :: Class1 -> Text
className = \ case
  Agree     -> "Agree"
  Known k   -> tshow k
  LateStart -> "LateStart"

-- | Whether a cut is a difference at all.
differs :: Class1 -> Bool
differs = \ case
  Agree             -> False
  Known SameWaiting -> False
  Known _           -> True
  LateStart         -> True

-- | What a class is, and where its exception ends.
class1Note :: Class1 -> Text
class1Note = \ case
  Agree     -> ""
  LateStart -> "#1273, open, not in unstable: a later call that starts later than the earlier one ended counts its deadlines from the wrong clock"
  Known k   -> case k of
    SameWaiting   -> "not a difference: a barrier waited at an end of a call, and the answers are the same"
    Loud          -> "known, #1266, loud (PR 3b must bring it to 0)"
    LostSide      -> "listed exception (Strategy's ruling): the answer of a call that ends there has to show the lost side while the other side can still fail at that instant; PR 3b does not change it, and it is not a pin for PR 3b to bring to 0"
    RefuseInOr    -> "known gap, NORM-LOG-SPEC 6.1 card S1 condition (3), not built"
    SilentNoRor   -> "known, #1266, silent, no ROR in the contract (PR 3b must bring it to 0)"
    SilentWithRor -> "known, #1266, silent, an ROR in the contract (PR 3b must bring it to 0)"
    LedgerDiffers -> "known, #1260 case 3: the answer is the same, the ledger or the notes differ (which side of an open ROR made a record: the first call files it under its own number for the ROR, the second takes a new one, so when a side wins the dropped side's record is not marked, and a RECALL in the second call reads it)"
    NoteOnly      -> "harmless, counted apart (Strategy's ruling): the answer is the same and only the note that an obligation was entered after its own deadline differs"
    Unexplained   -> "none of the above: a finding"

-- | A call answered with an error or a refusal: the user is told.
isLoudAnswer :: Text -> Bool
isLoudAnswer t = "error: " `Text.isPrefixOf` t || isRefusal t

-- | The class of a cut. Phase A's 'c2ClassOf' decides it, except that in the
-- second pass a cut whose answer is neither the one run's nor the answer of
-- the same cut when the calls start at the last event differs by the start
-- alone: the start is all that the two runs of the cut differ in. (Two answers
-- that both stop with an error are one class, whatever the error says.)
law1Class :: Pass -> Node -> Bool -> Answer -> Maybe Answer -> Answer -> Class1
law1Class pass root waits one pass1 cut
  | pass == AtNextEvent, Just p1 <- pass1, cut /= p1, cut /= one
  , not (isLoudAnswer (fst cut) && isLoudAnswer (fst p1)) = LateStart
  | otherwise = maybe Agree Known (c2ClassOf root waits one cut)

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
  L2Known1181    -> "known, #1181: two members of a barrier complete at one instant, and the roll's order decides which is last"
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
  ((wholeRes, wholeSteps) : _) ->
    let one = answerPair wholeRes
        waitMap = Map.fromList ([ (b, waitsIn res steps) | (RPrefix b, (res, steps)) <- rs ] <> [ (n, waitsIn wholeRes wholeSteps) ])
        pass1 = Map.fromList [ (e, answerPair res) | (RCut AtLastEvent e, (res, _)) <- rs ]
    in mconcat [ bump ("runs: " <> runKind r) | (r, _) <- rs ]
         <> bump "jobs"
         <> mconcat [ cutOne one waitMap pass1 p e res | (RCut p e, (res, _)) <- rs ]
         <> mconcat [ variantOne wholeRes v res | (RVariant v, (res, _)) <- rs ]
  where
    c = job.jobCase
    root = c.root
    n = length job.jobSyms
    evs = jobEvents job
    waitsIn res steps = hasBarrier root && barrierWaits (classify (refusalOf res) steps root)
    cutOne one waitMap pass1 p e res =
      let cut = answerPair res
          boundaries = nub (take (length e - 1) e)
          waits = or [ Map.findWithDefault False b waitMap | b <- boundaries ]
          cls = law1Class p root waits one (Map.lookup e pass1) cut
          name = className cls
          key = "L1 " <> tshow p <> " " <> name
          loud = isLoudAnswer (fst cut)
          starts = startsAt p job.jobTimes e
          text = Text.unlines (l1Snippet ("law 1, " <> tshow p <> ", " <> name <> " (contract " <> c.label <> ", instants " <> tshow job.jobProfile <> ")") job e starts one cut)
          identity = c.label <> "|" <> Text.intercalate "," (map evText evs) <> "|" <> tshow p <> "|" <> tshow e
          wrongFulfilled = fst cut == "FULFILLED" && fst one /= "FULFILLED"
      in bump key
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
-- known class, and the cuts that answer @FULFILLED@ where the one run does not
-- in the first pass.
isFindingKey :: Text -> Bool
isFindingKey k = any (`Text.isInfixOf` k) ["Unexplained", " other"] || "FULFILLED AtLastEvent" `Text.isPrefixOf` k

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
    <> [ pad 24 ("  " <> className c) <> Text.concat [ padL 34 (cell p c) | p <- passes ] <> "  " <> class1Note c | c <- class1s ]
    <> [ pad 24 "  FULFILLED, one run not" <> Text.concat [ padL 34 (tshow (count t ("FULFILLED " <> tshow p))) | p <- passes ] <> "  a cut answers FULFILLED where the one run answers otherwise"
       , ""
       , "LAW 2: the order of a roll, and of the sides of a RAND, decide nothing"
       , pad 24 "" <> Text.concat [ padL 34 (tshow v) | v <- variants ]
       , pad 24 "  runs of this law" <> Text.concat [ padL 34 (tshow (count t ("runs: law 2, " <> tshow v))) | v <- variants ] ]
    <> [ pad 24 ("  " <> l2Name c) <> Text.concat [ padL 34 (cell2 v c) | v <- variants ] <> "  " <> l2Note c | c <- l2Classes ]
  where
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

-- | The counts pinned for each scope. PR 3b must bring the classes of #1266
-- ('Loud', 'SilentNoRor', 'SilentWithRor') and the 1181 class to zero, and the
-- pins then fail, which is the signal to delete them. 'LostSide' is a listed
-- exception that PR 3b does not change (Strategy's ruling), 'LedgerDiffers' is
-- #1260 case 3, and the later start (#1273) is fixed in a change of its own,
-- which is not in unstable on 2026-12-24.
pinsFor :: Scope -> Maybe [Int]
pinsFor = \ case
  Ci      -> Just
    -- law 1, AtLastEvent: Agree, SameWaiting, Loud, LostSide, RefuseInOr, SilentNoRor, SilentWithRor, LedgerDiffers, NoteOnly, LateStart, Unexplained
    [ 12364, 3878, 5489, 1605, 138, 0, 0, 266, 0, 0, 0
    -- law 1, AtNextEvent, in the same order
    , 3693, 454, 3949, 0, 120, 0, 0, 200, 0, 5947, 0
    -- a cut that answers FULFILLED where the one run does not, in each pass
    , 0, 164
    -- law 2, RollReversed then SidesSwapped: agree, known1181, other
    , 1399, 0, 0, 1690, 0, 0 ]
  -- from a run of the six shares of the full scope on 2026-12-24 (674 s, with the code of this
  -- file), merged and checked against these with @L4_SMALL_MERGE@. An earlier run (810 s, before
  -- Strategy's rulings of the same day) had LedgerDiffers 5,083 and 3,415, which the rulings split
  -- into 4,405 and 678 and 3,067 and 348 (NoteOnly), and 8 refusals in law 2 that are now
  -- agreements; the whole scope has been run once with the rulings, and not twice.
  Full    -> Just
    [ 978984, 176911, 128052, 18175, 1936, 3880, 0, 4405, 678, 0, 0
    , 263141, 38552, 89057, 6, 1593, 2413, 0, 3067, 348, 387146, 0
    , 0, 12794
    , 82529, 12, 0, 41411, 0, 0 ]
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
  let keep c = maybe True (\ names -> any (`Text.isInfixOf` c.label) (filter (not . Text.null) (Text.splitOn "|" (Text.pack names)))) only
      blocks = [ (if allTimes then b {blockProfiles = [Weak]} else b) {blockCases = filter keep b.blockCases} | b <- blocksOf scope ]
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
  it "has the pair 83af1e8d72 got wrong in the ci scope" do
    map (.label) ciRegression `shouldBe` ["EVERY SHANT UPON EACH (2) LEST BREACH BY ROR EVERY MUST ONCE ALL HAVE (2) LEST BREACH BY"]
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
  case (merge, scope) of
    (Just dir, _) -> it "merges the shards of a run and prints the table" do
      names <- sort . filter ("shard-" `isPrefixOf`) <$> listDirectory dir
      files <- forM names \ f -> (\ txt -> (fromMaybe 0 (readMaybe (takeWhile isDigit (drop 6 f))), Text.unpack txt)) <$> Text.readFile (dir <> "/" <> f)
      let merged = mergeShards files
      for_ merged.mgPartial Text.putStrLn
      report scope blocks merged.mgTally Nothing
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
      it "sees #1266 without being told: a barrier waiting at an end of a call" \ r ->
        unless (isJust shard) $
          count r.tally "L1 AtLastEvent Loud" `shouldSatisfy` (> 0)
      it "sees the later start (#1273) in its second pass" \ r ->
        unless (isJust shard) $
          count r.tally "L1 AtNextEvent LateStart" `shouldSatisfy` (> 0)
      it "(the control: law 2's comparison tells a breach from a fulfilment, and one blamed party from another)" \ _ -> do
        let rule name party' = [ "GIVETH A DEONTIC Actor Action", name <> " MEANS (PARTY " <> party' <> " MUST a" <> Text.drop 1 party' <> " WITHIN 2)" ]
            src = Text.unlines $
              [ "DECLARE Actor IS ONE OF P0, P1", "DECLARE Action IS ONE OF a0, a1", "" ]
                <> rule "x" "P0" <> rule "y" "P1"
                <> [ "#EVAL (EVALTRACE x 0 (LIST (WAITUNTIL 5)))", "#EVAL (EVALTRACE x 0 (LIST (EVENT P0 a0 1)))", "#EVAL (EVALTRACE y 0 (LIST (WAITUNTIL 5)))" ]
        cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
        case checkWithImports (vfsFromList []) src of
          Left errs -> expectationFailure (show errs)
          Right c -> do
            (_, results) <- execEvalModuleWithEnv cfg c.tcdEntityInfo emptyEnvironment c.tcdModule
            case map l2Key results of
              [breachByP0, fulfilled, breachByP1] -> do
                breachByP0 `shouldNotBe` fulfilled
                breachByP0 `shouldNotBe` breachByP1
              keys -> expectationFailure ("expected three answers, got " <> show (length keys))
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
          Text.putStrLn ("FULFILLED where the one run does not, " <> tshow p <> ", by contract (" <> tshow (length rows) <> " contracts)" <> (if p == AtNextEvent then ", the first 10" else ""))
          for_ (if p == AtNextEvent then take 10 rows else rows) \ (n, label) -> Text.putStrLn ("  " <> padL 8 (tshow n) <> "  " <> label)
      Text.putStrLn ("rate: " <> tshow ran <> " runs in " <> tshow cpuS <> " CPU s, of which " <> tshow ckS <> " type-checking: "
        <> tshow (fromIntegral ran / max 0.001 cpuS :: Double) <> " runs per CPU second" <> maybe "" (\ r -> "; " <> tshow r.wall <> " s wall") (mr :: Maybe Result))
      Text.putStrLn ""
      -- the cases whole: five of a finding (what is not a known exception), one of the rest
      forM_ (Map.toList t.examples) \ (k, es) -> do
        let finding = any (`Text.isInfixOf` k) ["Unexplained", "other", "FULFILLED"]
            shown = if finding then es else take 1 es
        Text.putStrLn ("=== " <> k <> ": " <> tshow (length shown) <> " shown of " <> tshow (count t k))
        for_ shown Text.putStrLn
