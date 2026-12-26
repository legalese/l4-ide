{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE PatternSynonyms #-}
-- | SEESAW (EVERY-EACH-QUANTIFIER-SPEC §6.1.2): the laws a compound breach's
-- report keeps, checked over a few hundred generated contracts.
--
-- Each case is a tree of @RAND@ / @ROR@ over single obligations, every leaf a
-- different party and action, and a trace of idle @WAITUNTIL@ events and
-- acts. The generator is a fixed linear congruential sequence, so a failure
-- reproduces exactly; the case number is in the test's name.
--
--   * L0 — the instant is the tree's: with nobody acting and the trace past
--     every deadline, a @RAND@ is lost at the earliest deadline below it and
--     an @ROR@ at the latest, worked out inside out, and the decisive
--     failures are the leaves that set it.
--   * L1 — the order of the operands decides nothing: the tree and its
--     mirror image (every node's operands swapped) give the same verdict,
--     the same two instants and the same decisive failures. (A compound
--     still waiting prints its operands in the order they are written, so
--     two of those are compared only as still waiting.)
--   * L3 — an idle event decides nothing: adding a @WAITUNTIL@ between two
--     events leaves the verdict, the effective instant and the decisive
--     failures as they were. (The generator writes only @MUST@s; a kept
--     @SHANT@'s @HENCE@, where an idle event used to move the clock, is
--     witnessed in @jl4/examples/ok/breach-clocks.l4@ §5.)
--   * L4 — a breach stays: a trace that is breached at an instant is still
--     breached at that instant when more events follow.
--   * L5 — nothing is observed before it took effect.
--   * C3 — a reported breach is final (card S2 of the Semantics Rulings
--     bench, 2026-12-15, recorded in EVERY-EACH-QUANTIFIER-SPEC §6.1.2):
--     a breach that an
--     event later than its effective instant has passed keeps its instant
--     and decisive failures on every longer trace; before that event it is
--     provisional, and its decisive failures may only grow, at its instant.
--     Checked over a second generator, 'generatedS2', whose leaves may also
--     be prohibitions, obligations whose guard divides by zero, and leaves
--     whose failure is a declared breach, and whose events may share an
--     instant. The breach carries the mark ('Blame''s @provisional@), and
--     the mark is CSL's test. The strong form, where a later error must
--     not replace the breach, waits for the S2 build.
--   * C2 — a run cut into calls is the run (card S2, option A;
--     legalese/l4-ide#1260): @EVALTRACE@ over the first events, applied
--     again to the rest from the last event's time, reports exactly what one
--     call over all the events reports, the whole list of failures, both
--     instants, the provisional mark and the residual included, wherever the
--     cut falls and with a call for every event. Checked on the two
--     generators' trees, on EVERY, and on chains of HENCE and LEST whose
--     deadlines count from THE ARMING, THE DEADLINE and THE JOIN. None of
--     them makes a record: #1260's cases 3 to 5, about records, are in
--     RorSkipSpec and in jl4/examples/ok/rand-final/two-calls.l4. Groups still waiting for their members at a cut
--     (legalese/l4-ide#1266) have a list of their own.
--
--   * C1 — Hvitved's composition, with the ledger in use: the same trees,
--     each leaf now reading a record made before the tree (in its
--     @PROVIDED@) and making and reading records of its own (in its
--     @HENCE@), report exactly what the trees without the ledger report, the
--     sibling-read check never fires, and L0 and L1 still hold of them. And
--     a @RAND@ run in step (every operand takes an event before any takes
--     the next) reports exactly what it reported run one operand after the
--     other, as every @RAND@ ran before.
--     These are the operands that do not read each other's records, for
--     which smucclaw/l4-ide#1069's check must change nothing: a CSL conjunct
--     is a function of the trace alone (Hvitved's thesis, Def. 2.2.7, p. 35),
--     and so is a leaf whose only ledger reads are of its own records and of
--     records made before the compound started. L0's oracle is Hvitved's
--     verdict composition: the earlier breach of a @RAND@ (Def. 2.2.6, p. 35)
--     with the union of the parties on a tie, and the later breach of an
--     @ROR@ (Def. 2.2.10, p. 37). On an @ROR@ tie it also takes the union:
--     that is L4's @BothDecide@ (SEESAW), not CSL, which defines disjunction
--     only where blame is unique (Def. 2.2.11, p. 37).
--
-- What the laws do NOT cover, by design: operands that read one another's
-- records (a @RAND@ runs them in step and an @ROR@ is refused where the order
-- mattered, smucclaw/l4-ide#1069, pinned in "SiblingReadsSpec"), and an
-- @ROR@'s right operand after the left is fulfilled (§6.1.2, "What it does
-- not promise").
module BreachClocksSpec (spec, Verdict (..), verdictOf) where

import Data.Foldable (for_)
import Data.List (nub, sort, sortOn)
import Data.Maybe (fromMaybe, listToMaybe, mapMaybe)
import qualified Data.Aeson as Aeson
import qualified Data.Text as Text
import qualified Data.Text.Lazy as LText
import qualified Data.Text.Lazy.Encoding as LText
import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import Test.Hspec

import L4.API.VirtualFS (vfsFromList, checkWithImports)
import L4.Evaluate.ValueLazy
import L4.EvaluateLazy
import L4.EvaluateLazy.Machine (emptyEnvironment, pattern ValFulfilled)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.Print (prettyLayout)
import L4.EvaluateLazy.GraphVizOptions (defaultGraphVizOptions)
import L4.TracePolicy (TracePolicy, apiDefaultPolicy, fullTracePolicy)

-- | An obligation tree: a leaf is party/action @i@ due at @d@. A 'LeafK' is
-- a leaf of another kind, written only by S2's generator ('generatedS2').
data Tree = Leaf Int Integer | LeafK LeafKind Int Integer | Node RBinOp Tree Tree
  deriving stock (Eq, Show)

-- | S2's leaf kinds: a prohibition (broken by its party's act before @d@);
-- an obligation whose @PROVIDED@ divides by zero when its party acts; and an
-- obligation and a prohibition whose failure is a declared breach
-- (@LEST BREACH BY@ the leaf's party).
data LeafKind = Shant | MustErr | MustDecl | ShantDecl
  deriving stock (Eq, Show)

-- | One trace event: an idle tick, or leaf @i@'s party doing its action.
data Ev = Tick Integer | Act Int Integer
  deriving stock (Eq, Show)

evTime :: Ev -> Integer
evTime = \ case
  Tick t  -> t
  Act _ t -> t

mirror :: Tree -> Tree
mirror = \ case
  Leaf i d     -> Leaf i d
  LeafK k i d  -> LeafK k i d
  Node op l r  -> Node op (mirror r) (mirror l)

subtrees :: Tree -> [Tree]
subtrees = \ case
  t@(Node _ l r) -> t : subtrees l <> subtrees r
  t              -> [t]

-- | A verdict without its observed instant.
unobserved :: Verdict -> Verdict
unobserved = \ case
  v@Breached {} -> v {vObserved = Nothing}
  v             -> v

leaves :: Tree -> [(Int, Integer)]
leaves = \ case
  Leaf i d    -> [(i, d)]
  LeafK _ i d -> [(i, d)]
  Node _ l r  -> leaves l ++ leaves r

-- | L0's oracle: the instant a tree with every leaf missed is lost at, and
-- the leaves that set it.
oracle :: Tree -> (Integer, [(Int, Integer)])
oracle = \ case
  Leaf i d -> (d, [(i, d)])
  LeafK {} -> error "oracle: L0 is stated for MUST leaves only"
  Node op l r ->
    let (el, dl) = oracle l
        (er, dr) = oracle r
        pick = if op == ValRAnd then min else max
        e = pick el er
    in (e, (if el == e then dl else []) ++ (if er == e then dr else []))

-- | The tree as an L4 expression, every node bracketed.
render :: Tree -> Text.Text
render = \ case
  Leaf i d -> "(PARTY P" <> tshow i <> " MUST a" <> tshow i <> " WITHIN " <> tshow d <> ")"
  LeafK Shant i d -> "(PARTY P" <> tshow i <> " SHANT a" <> tshow i <> " WITHIN " <> tshow d <> ")"
  LeafK MustErr i d -> "(PARTY P" <> tshow i <> " MUST a" <> tshow i <> " PROVIDED (1 DIVIDED BY 0) GREATER THAN 0 WITHIN " <> tshow d <> ")"
  LeafK MustDecl i d -> "(PARTY P" <> tshow i <> " MUST a" <> tshow i <> " WITHIN " <> tshow d <> " LEST BREACH BY P" <> tshow i <> " BECAUSE \"declared\")"
  LeafK ShantDecl i d -> "(PARTY P" <> tshow i <> " SHANT a" <> tshow i <> " WITHIN " <> tshow d <> " LEST BREACH BY P" <> tshow i <> " BECAUSE \"declared\")"
  Node op l r -> "(" <> render l <> (if op == ValRAnd then " RAND " else " ROR ") <> render r <> ")"
  where
    tshow :: Show x => x -> Text.Text
    tshow = Text.pack . show

-- | C1's leaves: the same obligation, now reading OFFICIAL's @before@ (made
-- before the tree) in its @PROVIDED@, and making a record of its own and
-- reading it back in its @HENCE@. No leaf reads a cell another leaf writes.
renderLedger :: Tree -> Text.Text
renderLedger = \ case
  Leaf i d ->
    "(PARTY P" <> tshow i <> " MUST a" <> tshow i
      <> " PROVIDED (RECALL OFFICIAL's `before`) EQUALS JUST TRUE"
      <> " WITHIN " <> tshow d
      <> " HENCE RECORD `mine " <> tshow i <> "` IS " <> tshow i
      <> " HENCE COMMIT `done " <> tshow i <> "` IS ((RECALL `mine " <> tshow i <> "`) EQUALS JUST " <> tshow i <> ")"
      <> " HENCE FULFILLED)"
  t@LeafK {} -> render t
  Node op l r -> "(" <> renderLedger l <> (if op == ValRAnd then " RAND " else " ROR ") <> renderLedger r <> ")"
  where
    tshow :: Show x => x -> Text.Text
    tshow = Text.pack . show

traceLines :: [Ev] -> [Text.Text]
traceLines = map \ case
  Tick t  -> "  (WAITUNTIL " <> Text.pack (show t) <> ")"
  Act i t -> "  PARTY P" <> Text.pack (show i) <> " DOES a" <> Text.pack (show i) <> " AT " <> Text.pack (show t)

-- | A module with one rule per tree and one #TRACE per (tree, trace) pair.
moduleFor :: [(Tree, [Ev])] -> Text.Text
moduleFor = moduleWith render

-- | C1's module: each rule makes OFFICIAL's @before@, then runs the tree.
moduleForLedger :: [(Tree, [Ev])] -> Text.Text
moduleForLedger = moduleWith (\ t -> "COMMIT `before` IS TRUE HENCE " <> renderLedger t)

moduleWith :: (Tree -> Text.Text) -> [(Tree, [Ev])] -> Text.Text
moduleWith render' cs = Text.unlines $
  [ "DECLARE Actor IS ONE OF P0, P1, P2, P3, P4, P5, P6, P7"
  , "DECLARE Action IS ONE OF a0, a1, a2, a3, a4, a5, a6, a7"
  , "" ]
  <> concat
    [ [ "GIVETH A DEONTIC Actor Action"
      , "`c" <> Text.pack (show n) <> "` MEANS " <> render' t
      , ""
      , "#TRACE `c" <> Text.pack (show n) <> "` AT 0 WITH" ]
      <> (if null evs then ["  (WAITUNTIL 0)"] else traceLines evs)
      <> [""]
    | (n, (t, evs)) <- zip [0 :: Int ..] cs ]

-- | What a run reports, reduced to what the laws compare.
data Verdict
  = Breached
      { vKind      :: Text.Text            -- ^ the constructor
      , vEffective :: Maybe Rational
      , vObserved  :: Maybe Rational
      , vDecisive  :: [(Text.Text, Rational)] -- ^ the decisive failures, as (party, deadline), sorted
      , vProvisional :: Bool                  -- ^ card S2's provisional mark
      }
  | Fulfilled
  | Other Text.Text                        -- ^ a residual, or anything else, printed
  deriving stock (Eq, Show)

-- | A residual, and not an error ('verdictOf' prints both as 'Other').
isResidual :: Verdict -> Bool
isResidual = \ case
  Other t -> not ("error: " `Text.isPrefixOf` t)
  _       -> False

verdictOf :: EvalDirectiveResult -> Verdict
verdictOf res = case res.result of
  Reduction (Reduced (MkNF (ValBreached r))) ->
    let b = breachBlame r
        entries = foldr (:) [] (blameList b)
        dec = [ e | (i, e) <- zip [0 :: Int ..] entries, i `elem` decisiveIndices b ]
    in Breached
      { vKind = case r of
          DeadlineMissed {} -> "deadline missed"
          ExplicitBreach {} -> "explicit"
      , vEffective = breachEffective b
      , vObserved  = breachObserved b
      , vDecisive  = sort (mapMaybe entryKey dec)
      , vProvisional = b.provisional
      }
  Reduction (Reduced (MkNF ValFulfilled)) -> Fulfilled
  Reduction (Reduced nf) -> Other (prettyLayout nf)
  Reduction (ReducedErrored e) -> Other ("error: " <> Text.unlines (prettyEvalException e))
  other -> Other (Text.pack (show other))
  where
    entryKey = \ case
      MissedDeadline p _ d _ -> Just (prettyLayout p, d)
      -- a declared breach is keyed by its party, marked, and its effective
      -- instant (only S2's generator writes one)
      DeclaredBreach (Just p) _ (Just t) -> Just (prettyLayout p <> " declared", t.effective)
      DeclaredBreach {}      -> Nothing

fixedNow :: UTCTime
fixedNow = UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0)

runCases :: [(Tree, [Ev])] -> IO [Verdict]
runCases = runModule . moduleFor

runLedgerCases :: [(Tree, [Ev])] -> IO [Verdict]
runLedgerCases = runModule . moduleForLedger

-- | The raw results of a module's directives, for the tests that read what is
-- printed and serialised.
runRaw :: Text.Text -> IO [EvalDirectiveResult]
runRaw src = do
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  case checkWithImports (vfsFromList []) src of
    Left errs -> [] <$ expectationFailure ("typecheck failed: " <> show errs)
    Right r -> snd <$> execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule

-- | Whether a breach result prints its provisional mark, and whether its JSON
-- carries the key; 'Nothing' for any other result.
printed, serialised :: EvalDirectiveResult -> Maybe Bool
printed res = case res.result of
  Reduction (Reduced nf@(MkNF (ValBreached _))) -> Just ("DEONTIC BREACHED, PROVISIONALLY:" `Text.isPrefixOf` prettyLayout nf)
  _ -> Nothing
serialised res = case res.result of
  Reduction (Reduced (MkNF (ValBreached r))) -> Just ("\"provisional\":true" `LText.isInfixOf` LText.decodeUtf8 (Aeson.encode r))
  _ -> Nothing

runModule :: Text.Text -> IO [Verdict]
runModule = runModuleWith True apiDefaultPolicy

-- | 'runModule' under a trace policy, with a @RAND@'s operands in step or,
-- with 'False', one after the other, as every @RAND@ ran before
-- smucclaw/l4-ide#1069's option A (Note [Operands in step] in
-- "L4.EvaluateLazy.Machine"): that is C1's baseline.
runModuleWith :: Bool -> TracePolicy -> Text.Text -> IO [Verdict]
runModuleWith inStep = runModuleCfg (\ cfg -> cfg {operandsInStep = inStep})

-- | 'runModule' with a @RAND@'s operands in step but every @ROR@ run one
-- alternative after the other, as before NORM-LOG-SPEC N17: C1's
-- comparison of the two orders for a @RAND@, which N17's drop would
-- otherwise mix in wherever an @ROR@ is open at the end of the stream.
runModuleRandInStep :: Text.Text -> IO [Verdict]
runModuleRandInStep = runModuleCfg (\ cfg -> cfg {rorInStep = False}) apiDefaultPolicy

runModuleCfg :: (EvalConfig -> EvalConfig) -> TracePolicy -> Text.Text -> IO [Verdict]
runModuleCfg change policy src = do
  cfg0 <- resolveEvalConfig (Just fixedNow) policy
  let cfg = change cfg0
  case checkWithImports (vfsFromList []) src of
    Left errs -> do
      expectationFailure ("typecheck failed: " <> show errs)
      pure []
    Right r -> do
      (_, results) <- execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
      pure (map verdictOf results)

-- ---------------------------------------------------------------------------
-- The generator: a fixed linear congruential sequence.

newtype Gen = Gen Integer

next :: Gen -> (Integer, Gen)
next (Gen s) = let s' = (s * 6364136223846793005 + 1442695040888963407) `mod` (2 ^ (64 :: Int)) in (s' `div` 65536, Gen s')

below :: Integer -> Gen -> (Integer, Gen)
below n g = let (x, g') = next g in (x `mod` n, g')

-- | A tree of 2 to 5 leaves with deadlines in [1, 12]; equal deadlines are
-- common on purpose, since ties are what the old rule got wrong.
genTree :: Gen -> (Tree, Gen)
genTree g0 =
  let (k, g1) = below 4 g0
  in go (fromIntegral k + 2) 0 g1
  where
    go :: Int -> Int -> Gen -> (Tree, Gen)
    go 1 i g = let (d, g') = below 12 g in (Leaf i (d + 1), g')
    go n i g =
      let (split, g1) = below (fromIntegral n - 1) g
          nl = fromIntegral split + 1
          (opBit, g2) = below 2 g1
          op = if opBit == 0 then ValRAnd else ValROr
          (l, g3) = go nl i g2
          (r, g4) = go (n - nl) (i + nl) g3
      in (Node op l r, g4)

-- | Up to four events at distinct times in [1, 20]: idle ticks, and acts by
-- leaves of the tree (on time or late).
genTrace :: Tree -> Gen -> ([Ev], Gen)
genTrace t g0 =
  let (n, g1) = below 5 g0
      (times, g2) = distinctTimes (fromIntegral n) [] g1
      (evs, g3) = foldl step ([], g2) (sort times)
  in (reverse evs, g3)
  where
    ls = leaves t
    step (acc, g) time =
      let (actBit, g1) = below 3 g
      in if actBit == 0 && not (null ls)
           then let (li, g2) = below (fromIntegral (length ls)) g1
                    (i, _) = ls !! fromIntegral li
                in (Act i time : acc, g2)
           else (Tick time : acc, g1)
    distinctTimes :: Int -> [Integer] -> Gen -> ([Integer], Gen)
    distinctTimes 0 acc g = (acc, g)
    distinctTimes k acc g =
      let (x, g') = below 20 g
          v = x + 1
      in if v `elem` acc then distinctTimes k acc g' else distinctTimes (k - 1) (v : acc) g'

generated :: Int -> [(Tree, [Ev])]
generated n = take n (go (Gen 20261009))
  where
    go g = let (t, g1) = genTree g
               (evs, g2) = genTrace t g1
           in (t, evs) : go g2

-- | S2's generator (card S2 of the Semantics Rulings bench, ruled
-- 2026-12-15): leaves of all three kinds, deadlines in [1, 8], and up to
-- four events in [1, 10] that may share an instant, so that a breach can be
-- reported at the instant another leaf's miss is still to be revealed.
-- Trees have 2 to 4 leaves, and every trace has at least one event.
genTreeS2 :: Gen -> (Tree, Gen)
genTreeS2 g0 =
  let (k, g1) = below 3 g0
  in go (fromIntegral k + 2) 0 g1
  where
    go :: Int -> Int -> Gen -> (Tree, Gen)
    go 1 i g =
      let (d, g1) = below 8 g
          (kind, g2) = below 5 g1
          leaf = case kind of
            0 -> Leaf i (d + 1)
            1 -> LeafK Shant i (d + 1)
            2 -> LeafK MustErr i (d + 1)
            3 -> LeafK MustDecl i (d + 1)
            _ -> LeafK ShantDecl i (d + 1)
      in (leaf, g2)
    go n i g =
      let (split, g1) = below (fromIntegral n - 1) g
          nl = fromIntegral split + 1
          (opBit, g2) = below 2 g1
          op = if opBit == 0 then ValRAnd else ValROr
          (l, g3) = go nl i g2
          (r, g4) = go (n - nl) (i + nl) g3
      in (Node op l r, g4)

genTraceS2 :: Tree -> Gen -> ([Ev], Gen)
genTraceS2 t g0 =
  let (n, g1) = below 4 g0
      (times, g2) = draw (fromIntegral n + 1) [] g1
      (evs, g3) = foldl step ([], g2) (sort times)
  in (reverse evs, g3)
  where
    ls = leaves t
    step (acc, g) time =
      let (actBit, g1) = below 2 g
      in if actBit == 0 && not (null ls)
           then let (li, g2) = below (fromIntegral (length ls)) g1
                    (i, _) = ls !! fromIntegral li
                in (Act i time : acc, g2)
           else (Tick time : acc, g1)
    draw :: Int -> [Integer] -> Gen -> ([Integer], Gen)
    draw 0 acc g = (acc, g)
    draw k acc g = let (x, g') = below 10 g in draw (k - 1) (x + 1 : acc) g'

generatedS2 :: Int -> [(Tree, [Ev])]
generatedS2 n = take n (go (Gen 20261215))
  where
    go g = let (t, g1) = genTreeS2 g
               (evs, g2) = genTraceS2 t g1
           in (t, evs) : go g2

-- | The two cases the S2 ruling names, and a third, as trees: @pNoX RAND qy5@ on
-- @[(P, x, 5)]@ (d04 Q), and @px RAND qyErrLate@ on
-- @[WAITUNTIL 6, (Q, y, 7)]@ (d04 D).
namedS2 :: [(Tree, [Ev])]
namedS2 =
  [ (Node ValRAnd (LeafK Shant 0 10) (Leaf 1 5), [Act 0 5])
  , (Node ValRAnd (Leaf 0 5) (LeafK MustErr 1 10), [Tick 6, Act 1 7])
  -- not named by the ruling: d04 Q with the prohibition's failure a declared
  -- breach, the shape of a Commons breach (every Commons breach is declared)
  , (Node ValRAnd (LeafK ShantDecl 0 10) (Leaf 1 5), [Act 0 5])
  ]

-- | C3, a definite firing instant (EXORCISM's criterion; card S2 of the
-- Semantics Rulings bench, 2026-12-15, recorded in
-- EVERY-EACH-QUANTIFIER-SPEC §6.1.2):
-- every prefix of a case's trace is run, and so is the whole trace followed
-- by a tick at 100. A prefix that is breached at effective instant @e@ is
-- SETTLED when one of its events is later than @e@ (CSL's test, the ruling's
-- condition 1) and PROVISIONAL otherwise. Every longer run must then be
-- breached at @e@: with the same decisive failures if the shorter was
-- settled, and with at least them if it was provisional (a provisional
-- decisive set may grow at its own instant). With @strong@, a longer run
-- that ends in an error is a counterexample too, since the ruling puts a
-- later error beside the breach; without it, only answers are compared.
data C3Run = C3Run { c3Case :: Int, c3Prefix :: Int, c3Trace :: [Ev], c3Verdict :: Verdict }

c3Runs :: [(Tree, [Ev])] -> IO [C3Run]
c3Runs cs = do
  let runs = [ (n, t, k, tr) | (n, (t, evs)) <- zip [0 :: Int ..] cs
                             , (k, tr) <- zip [1 :: Int ..] ([ take j evs | j <- [1 .. length evs] ] <> [evs <> [Tick 100]]) ]
  vs <- runCases [ (t, tr) | (_, t, _, tr) <- runs ]
  pure [ C3Run n k tr v | ((n, _, k, tr), v) <- zip runs vs ]

-- | The counterexamples to C3 among the runs, as (case, shorter prefix,
-- longer prefix, their verdicts).
c3Counterexamples :: Bool -> [C3Run] -> [(Int, Int, Int, Verdict, Verdict)]
c3Counterexamples strong runs =
  [ (a.c3Case, a.c3Prefix, b.c3Prefix, a.c3Verdict, b.c3Verdict)
  | a <- runs, b <- runs
  , a.c3Case == b.c3Case, b.c3Prefix > a.c3Prefix
  , not (keeps a b)
  ]
  where
    keeps a b = case (a.c3Verdict, b.c3Verdict) of
      (Breached {vEffective = ea, vDecisive = da}, Breached {vEffective = eb, vDecisive = db})
        | settledAt ea a.c3Trace -> (ea, da) == (eb, db)
        | otherwise              -> ea == eb && all (`elem` db) da
      (Breached {}, Other t) | "error: " `Text.isPrefixOf` t -> not strong
      (Breached {}, _) -> False
      _ -> True
    settledAt e tr = case e of
      Just e' -> any (\ ev -> fromInteger (evTime ev) > e') tr
      Nothing -> True

-- | C2's calls: the contract over the events cut into the given parts, each
-- part a call that starts at the last event of the parts before it.
inCalls :: Text.Text -> [[Text.Text]] -> [[Integer]] -> Text.Text
inCalls = inCallsFrom AtLastEvent

-- | Where a later call starts: at the last event of the calls before it, or as
-- late as its own first event, and a while after them when it has none.
data CallStart = AtLastEvent | AtNextEvent

inCallsFrom :: CallStart -> Text.Text -> [[Text.Text]] -> [[Integer]] -> Text.Text
inCallsFrom from contract parts times = foldl call contract (zip3 starts parts [0 :: Int ..])
  where
    starts = case from of
      AtLastEvent -> ends
      AtNextEvent -> 0 : [ fromMaybe (end + 3) (listToMaybe ts) | (end, ts) <- drop 1 (zip ends times) ]
    ends = map lastOr0 (scanl (<>) [] times)
    lastOr0 ts = if null ts then 0 else last ts
    call c (start, evs, _) = "(EVALTRACE " <> c <> " " <> Text.pack (show start) <> " " <> listOf evs <> ")"
    listOf evs = if null evs then "EMPTY" else "(LIST " <> Text.intercalate ", " evs <> ")"

eventValue :: Ev -> Text.Text
eventValue = \ case
  Tick t  -> "(WAITUNTIL " <> Text.pack (show t) <> ")"
  Act i t -> "(EVENT P" <> Text.pack (show i) <> " a" <> Text.pack (show i) <> " " <> Text.pack (show t) <> ")"

-- | Every way C2 cuts a trace: in two at every place, the end included (so
-- that the second call is given nothing), and with a call for every event.
cuts :: [a] -> [[[a]]]
cuts evs = [ [take j evs, drop j evs] | j <- [1 .. length evs] ] <> [ map pure evs | length evs > 2 ]

-- | C2 over named rules: each rule's name, its events as (value, time), and
-- the declarations. The answers of one call and of every cut, printed whole
-- and serialised, so that nothing a user could read is left out.
c2Runs :: Text.Text -> [(Text.Text, [(Text.Text, Integer)])] -> IO [(Text.Text, Int, Text.Text, Text.Text)]
c2Runs = c2RunsFrom AtLastEvent

c2RunsFrom :: CallStart -> Text.Text -> [(Text.Text, [(Text.Text, Integer)])] -> IO [(Text.Text, Int, Text.Text, Text.Text)]
c2RunsFrom from decls cases = do
  let runs = [ (rule, k, cut) | (rule, evs) <- cases, (k, cut) <- zip [0 :: Int ..] ([evs] : cuts evs) ]
      directives = [ "#EVAL " <> inCallsFrom from ("`" <> rule <> "`") (map (map fst) cut) (map (map snd) cut) | (rule, _, cut) <- runs ]
  results <- runRaw (decls <> Text.unlines directives)
  length results `shouldBe` length runs
  let answers = [ (rule, k, report res) | ((rule, k, _), res) <- zip runs results ]
      whole = [ (rule, a) | (rule, 0, a) <- answers ]
  pure [ (rule, k, one, a) | (rule, k, a) <- answers, k > 0, Just one <- [lookup rule whole] ]
  where
    report res = case res.result of
      Reduction (Reduced nf@(MkNF v@(ValBreached _))) -> prettyLayout nf <> "\n" <> LText.toStrict (LText.decodeUtf8 (Aeson.encode v))
      Reduction (Reduced nf) -> prettyLayout nf
      Reduction (ReducedErrored e) -> "error: " <> Text.unlines (prettyEvalException e)
      other -> Text.pack (show other)

-- | C2's trees, one rule each.
c2Trees :: [(Tree, [Ev])] -> IO [(Text.Text, Int, Text.Text, Text.Text)]
c2Trees = c2TreesFrom AtLastEvent

c2TreesFrom :: CallStart -> [(Tree, [Ev])] -> IO [(Text.Text, Int, Text.Text, Text.Text)]
c2TreesFrom from cs = c2RunsFrom from decls [ (name n, [ (eventValue e, evTime e) | e <- evs ]) | (n, (_, evs)) <- zip [0 :: Int ..] cs ]
  where
    name n = "c" <> Text.pack (show n)
    decls = Text.unlines $
      [ "DECLARE Actor IS ONE OF P0, P1, P2, P3, P4, P5, P6, P7"
      , "DECLARE Action IS ONE OF a0, a1, a2, a3, a4, a5, a6, a7"
      , "" ]
      <> concat [ [ "GIVETH A DEONTIC Actor Action", "`" <> name n <> "` MEANS " <> render t, "" ] | (n, (t, _)) <- zip [0 :: Int ..] cs ]

-- | An idle tick halfway between two events of the trace (or before the
-- first), at a time no event has: L3's stutter.
stutter :: [Ev] -> Maybe [Ev]
stutter evs = case sortOn evTime evs of
  [] -> Nothing
  (e : rest) ->
    let ts = 0 : map evTime (e : rest)
        gaps = [ (a, b) | (a, b) <- zip ts (drop 1 ts), b - a >= 2 ]
    in case gaps of
         ((a, _) : _) -> Just (sortOn evTime (Tick (a + 1) : evs))
         []           -> Nothing

spec :: Spec
spec = describe "a compound breach's report (SEESAW, spec §6.1.2)" do
  let cs = generated 240

  it "L0: with nobody acting, the tree decides the instant and the decisive leaves" do
    let quiet = [ (t, [Tick 100]) | (t, _) <- take 120 cs ]
    vs <- runCases quiet
    for_ (zip3 [0 :: Int ..] quiet vs) \ (n, (t, _), v) -> do
      let (e, dec) = oracle t
      case v of
        Breached {vEffective, vDecisive} -> do
          (n, vEffective) `shouldBe` (n, Just (fromInteger e))
          (n, vDecisive) `shouldBe` (n, sort [ ("P" <> Text.pack (show i), fromInteger d) | (i, d) <- dec ])
        other -> expectationFailure ("case " <> show n <> ": expected a breach, got " <> show other)

  it "L1: the tree and its mirror image report the same thing" do
    let paired = concat [ [(t, evs), (mirror t, evs)] | (t, evs) <- cs ]
    vs <- runCases paired
    for_ (zip [0 :: Int ..] (pairs vs)) \ (n, (a, b)) ->
      (n, settled a) `shouldBe` (n, settled b)

  it "L3: an idle event between two others changes neither the verdict nor the effective instant" do
    let stuttered = [ (n, t, evs, evs') | (n, (t, evs)) <- zip [0 :: Int ..] cs, Just evs' <- [stutter evs] ]
    vs <- runCases (concat [ [(t, evs), (t, evs')] | (_, t, evs, evs') <- stuttered ])
    for_ (zip stuttered (pairs vs)) \ ((n, _, _, _), (a, b)) ->
      (n, withoutObservation a) `shouldBe` (n, withoutObservation b)

  it "L4: a trace breached at an instant is still breached at that instant when more events follow" do
    let extended = [ (n, t, evs) | (n, (t, evs)) <- zip [0 :: Int ..] (cs <> namedS2 <> generatedS2 200), not (null evs) ]
        withMore evs = evs <> [Tick 100]
    vs <- runCases (concat [ [(t, evs), (t, withMore evs)] | (_, t, evs) <- extended ])
    -- restated for card S2 (2026-12-15): a breach marked provisional may
    -- still gain decisive failures at its instant, and the tick at 100
    -- settles it
    for_ (zip extended (pairs vs)) \ ((n, _, _), (a, b)) -> case (a, b) of
      (Breached {vProvisional = True, vEffective = ea, vDecisive = da}, Breached {vProvisional = pb, vEffective = eb, vDecisive = db}) ->
        (n, ea, all (`elem` db) da, pb) `shouldBe` (n, eb, True, False)
      (Breached {}, _) -> (n, withoutObservation b) `shouldBe` (n, withoutObservation a)
      _                -> pure ()

  describe "C1: leaves that use the ledger but do not read each other's records (smucclaw/l4-ide#1069)" do
    it "report exactly what the same trees without the ledger report, and none is refused" do
      plain <- runCases cs
      withLedger <- runLedgerCases cs
      length withLedger `shouldBe` length cs
      for_ (zip3 [0 :: Int ..] plain withLedger) \ (n, a, b) -> do
        (n, refused b) `shouldBe` (n, False)
        (n, settled b) `shouldBe` (n, settled a)

    -- restated for NORM-LOG-SPEC N17 (S2 build PR 3a, 2026-12-15): an
    -- ROR in step drops a lost alternative from the residual it leaves, so
    -- the residuals are compared with the ROR run one alternative after the
    -- other, and the next case compares the ROR in step on its verdicts
    it "report the same, residuals included, run in step as run one operand after the other, with the ledger and without (every ROR run one alternative after the other)" do
      for_ [("with the ledger" :: Text.Text, moduleForLedger cs), ("without", moduleFor cs)] \ (label, src) -> do
        inStep <- runModuleRandInStep src
        oneAfterOther <- runModuleWith False apiDefaultPolicy src
        (label, length inStep, length oneAfterOther) `shouldBe` (label, length cs, length cs)
        for_ (zip3 [0 :: Int ..] inStep oneAfterOther) \ (n, a, b) ->
          (label, n, a) `shouldBe` (label, n, b)

    it "report the same verdicts with every ROR in step too, and leave a residual where one operand after the other leaves one" do
      for_ [("with the ledger" :: Text.Text, moduleForLedger cs), ("without", moduleFor cs)] \ (label, src) -> do
        inStep <- runModule src
        oneAfterOther <- runModuleWith False apiDefaultPolicy src
        (label, length inStep, length oneAfterOther) `shouldBe` (label, length cs, length cs)
        for_ (zip3 [0 :: Int ..] inStep oneAfterOther) \ (n, a, b) -> case b of
          Other _ -> (label, n, isResidual a) `shouldBe` (label, n, True)
          _       -> (label, n, a) `shouldBe` (label, n, b)

    it "report the same traced as untraced (every directive traced, as the REPL traces them)" do
      for_ [("with the ledger" :: Text.Text, moduleForLedger cs), ("without", moduleFor cs)] \ (label, src) -> do
        untraced <- runModule src
        traced <- runModuleWith True tracedPolicy src
        (label, length traced) `shouldBe` (label, length cs)
        for_ (zip3 [0 :: Int ..] untraced traced) \ (n, a, b) ->
          (label, n, a) `shouldBe` (label, n, b)

    it "(the comparison's control: with operandsInStep off a RAND really runs one operand after the other, and traced it runs in step)" do
      -- the reader on the left reads at 400 a record the right side makes at
      -- 10: in step it answers; one operand after the other it is refused
      let src = Text.unlines
            [ "DECLARE Party IS ONE OF L"
            , "DECLARE Act IS ONE OF notice, possession"
            , "GIVETH A DEONTIC Party Act"
            , "`n` MEANS PARTY L MAY notice WITHIN 100 HENCE COMMIT `given` IS TRUE HENCE FULFILLED LEST FULFILLED"
            , "GIVETH A DEONTIC Party Act"
            , "`p` MEANS PARTY L MAY possession PROVIDED (RECALL OFFICIAL's `given`) EQUALS JUST TRUE WITHIN 1000 HENCE FULFILLED LEST FULFILLED"
            , "GIVETH A DEONTIC Party Act"
            , "`both` MEANS `p` RAND `n`"
            , "#TRACE `both` AT 0 WITH"
            , "  PARTY L DOES notice AT 10"
            , "  PARTY L DOES possession AT 400"
            ]
      inStep <- runModule src
      oneAfterOther <- runModuleWith False apiDefaultPolicy src
      traced <- runModuleWith True tracedPolicy src
      inStep `shouldBe` [Fulfilled]
      map refused oneAfterOther `shouldBe` [True]
      traced `shouldBe` [Fulfilled]

    it "L0: with nobody acting, Hvitved's composition decides the instant and the blamed parties" do
      let quiet = [ (t, [Tick 100]) | (t, _) <- take 120 cs ]
      vs <- runLedgerCases quiet
      for_ (zip3 [0 :: Int ..] quiet vs) \ (n, (t, _), v) -> do
        let (e, dec) = oracle t
        case v of
          Breached {vEffective, vDecisive} -> do
            (n, vEffective) `shouldBe` (n, Just (fromInteger e))
            (n, vDecisive) `shouldBe` (n, sort [ ("P" <> Text.pack (show i), fromInteger d) | (i, d) <- dec ])
          other -> expectationFailure ("case " <> show n <> ": expected a breach, got " <> show other)

    it "L1: the order of the operands decides nothing" do
      let paired = concat [ [(t, evs), (mirror t, evs)] | (t, evs) <- cs ]
      vs <- runLedgerCases paired
      for_ (zip [0 :: Int ..] (pairs vs)) \ (n, (a, b)) ->
        (n, settled a) `shouldBe` (n, settled b)

  describe "C3 (card S2 of the Semantics Rulings bench, 2026-12-15): a reported breach is final" do
    let s2 = namedS2 <> generatedS2 200
    it "C3: a settled breach keeps its instant and decisive failures, a provisional one may only gain failures at its instant" do
      runs <- c3Runs s2
      c3Counterexamples False runs `shouldBe` []
    it "C3, strong: an error later in the trace goes beside the breach" do
      pendingWith "card S2: an error beside the breach is not built (PR 5 of the S2 build)"
      runs <- c3Runs s2
      c3Counterexamples True runs `shouldBe` []
    it "(the control: as built, the strong C3 fails on the ruling's error case, and only by the error)" do
      runs <- c3Runs (take 2 namedS2)
      [ (n, i, j) | (n, i, j, _, _) <- c3Counterexamples True runs ] `shouldBe` [(1, 1, 2), (1, 1, 3)]
      [ (n, i, j) | (n, i, j, _, _) <- c3Counterexamples False runs ] `shouldBe` []
    it "(the control: the ruling's provisional case widens at its instant, and C3 allows it)" do
      runs <- c3Runs (take 1 namedS2)
      map (unobserved . (.c3Verdict)) runs `shouldBe`
        [ Breached "deadline missed" (Just 5) Nothing [("P0", 5)] True
        , Breached "deadline missed" (Just 5) Nothing [("P0", 5), ("P1", 5)] False
        ]
    it "(the control: a provisional breach anchored on a declared breach widens at its instant, and its anchor moves to the miss)" do
      -- the instants stay (effective and observed 5); the constructor moves
      -- from explicit to deadline missed, because a missed deadline is
      -- preferred as anchor ('Blame'): what a provisional breach may change
      runs <- c3Runs (drop 2 namedS2)
      map (.c3Verdict) runs `shouldBe`
        [ Breached "explicit" (Just 5) (Just 5) [("P0 declared", 5)] True
        , Breached "deadline missed" (Just 5) (Just 5) [("P0 declared", 5), ("P1", 5)] False
        ]
    it "(the control: the generated cases reach breached prefixes, every new leaf kind and shared instants)" do
      runs <- c3Runs (generatedS2 200)
      let breached = length [ () | C3Run {c3Verdict = Breached {}} <- runs ]
          errored = length [ () | C3Run {c3Verdict = Other t} <- runs, "error: " `Text.isPrefixOf` t ]
          kinds = concat [ [ k | LeafK k _ _ <- subtrees t ] | (t, _) <- generatedS2 200 ]
          shared = length [ () | (_, evs) <- generatedS2 200, let ts = map evTime evs, length ts /= length (nub ts) ]
      (breached > 50, errored > 10, all (`elem` kinds) [Shant, MustErr, MustDecl, ShantDecl], shared > 10) `shouldBe` (True, True, True, True)
    it "the provisional mark is CSL's test: never on a breach an event later than its instant has passed" do
      runs <- c3Runs s2
      [ (r.c3Case, r.c3Prefix) | r@C3Run {c3Verdict = Breached {vProvisional = True, vEffective = Just e}} <- runs
                               , any (\ ev -> fromInteger (evTime ev) > e) r.c3Trace ] `shouldBe` []
    it "C3 by the mark: a breach without the provisional mark keeps its instant and decisive failures on every longer trace that answers" do
      runs <- c3Runs s2
      [ (a.c3Case, a.c3Prefix, b.c3Prefix)
        | a@C3Run {c3Verdict = Breached {vProvisional = False, vEffective = ea, vDecisive = da}} <- runs
        , b@C3Run {c3Verdict = Breached {vEffective = eb, vDecisive = db}} <- runs
        , a.c3Case == b.c3Case, b.c3Prefix > a.c3Prefix
        , (ea, da) /= (eb, db) ] `shouldBe` []
    it "an EVERY barrier and an EVERY fork carry the mark as a RAND does" do
      let src = Text.unlines
            [ "DECLARE Actor IS ONE OF P0, P1"
            , "DECLARE Action IS ONE OF x"
            , "members MEANS LIST P0, P1"
            , "GIVETH A DEONTIC Actor Action"
            , "`barrier` MEANS EVERY p IN members SHANT x WITHIN 10 ONCE ALL HAVE HENCE FULFILLED"
            , "GIVETH A DEONTIC Actor Action"
            , "`fork` MEANS EVERY p IN members SHANT x WITHIN 10"
            ]
          traces = [ ["  PARTY P0 DOES x AT 5"]
                   , ["  PARTY P0 DOES x AT 5", "  PARTY P1 DOES x AT 5"]
                   , ["  PARTY P0 DOES x AT 5", "  (WAITUNTIL 6)"] ]
          directives = concat [ ["#TRACE `" <> r <> "` AT 0 WITH"] <> tr <> [""] | r <- ["barrier", "fork"], tr <- traces ]
      vs <- map verdictOf <$> runRaw (src <> Text.unlines directives)
      [ (v.vEffective, v.vDecisive, v.vProvisional) | v@Breached {} <- vs ] `shouldBe` concat (replicate 2
        [ (Just 5, [("P0", 5)], True)
        -- both broken at 5 and nothing left open: nothing can grow
        , (Just 5, [("P0", 5), ("P1", 5)], False)
        , (Just 5, [("P0", 5)], False) ])
    it "(the control: the generated cases reach provisional breaches)" do
      runs <- c3Runs (generatedS2 200)
      length [ () | C3Run {c3Verdict = Breached {vProvisional = True}} <- runs ] > 10 `shouldBe` True
    it "a provisional verdict is printed and serialised as provisional" do
      [r1, r2] <- runRaw (moduleFor [ (t, tr) | (t, evs) <- take 1 namedS2, tr <- [evs, evs <> [Tick 100]] ])
      (printed r1, printed r2) `shouldBe` (Just True, Just False)
      (serialised r1, serialised r2) `shouldBe` (Just True, Just False)

  describe "C2 (card S2, option A; legalese/l4-ide#1260): a run cut into calls is the run" do
    let differ runs = [ x | x@(_, _, one, cut) <- runs, one /= cut ]
        s2 = namedS2 <> generatedS2 400
    it "on trees of obligations, prohibitions, declared breaches and guards that err" do
      runs <- c2Trees s2
      length runs > 800 `shouldBe` True
      differ runs `shouldBe` []
    it "on the first generator's trees, which have more leaves and later deadlines" do
      runs <- c2Trees (filter (not . null . snd) cs)
      differ runs `shouldBe` []
    it "and it is still that where a later call starts as late as its own first event: a deadline is a date, and does not move (legalese/l4-ide#1273)" do
      runs <- c2TreesFrom AtNextEvent s2
      differ runs `shouldBe` []
      more <- c2TreesFrom AtNextEvent (filter (not . null . snd) cs)
      differ more `shouldBe` []
    it "a start that is late reveals nothing: a breach stays provisional, and the lost side of an open choice stays, until an event comes (legalese/l4-ide#1273)" do
      let src = Text.unlines $
            [ "DECLARE Actor IS ONE OF P, Q, R"
            , "DECLARE Action IS ONE OF x, y, z"
            , "GIVETH A DEONTIC Actor Action"
            -- both sides fail at 3, and a call that ends at 3 sees P's only
            , "`both at 3` MEANS (PARTY R MUST z WITHIN 3) RAND (PARTY P SHANT x WITHIN 9)"
            , "GIVETH A DEONTIC Actor Action"
            , "`either at 3` MEANS (PARTY R SHANT z WITHIN 9) ROR (PARTY P MUST x WITHIN 3)"
            , "GIVETH A DEONTIC Actor Action"
            , "`first of both` MEANS EVALTRACE `both at 3` 0 (LIST (EVENT P x 3))"
            , "GIVETH A DEONTIC Actor Action"
            , "`first of either` MEANS EVALTRACE `either at 3` 0 (LIST (EVENT R z 3))"
            , "#EVAL EVALTRACE `first of both` 5 EMPTY"
            , "#EVAL EVALTRACE (`first of both` RAND (PARTY Q MUST y WITHIN 9)) 5 EMPTY"
            , "#EVAL EVALTRACE (EVALTRACE `first of both` 5 EMPTY) 5 (LIST (WAITUNTIL 5))"
            , "#EVAL EVALTRACE (EVALTRACE `first of either` 5 EMPTY) 5 (LIST (WAITUNTIL 9))" ]
      vs <- map verdictOf <$> runRaw src
      [ (v.vProvisional, v.vDecisive) | v@Breached {} <- vs ] `shouldBe`
        [ (True, [("P", 3)]), (True, [("P", 3)]), (False, [("P", 3), ("R", 3)]), (False, [("P", 3), ("R", 3)]) ]
    it "a compound written out where another rule goes on is resumed as it is under a name, and only a next step begins anew (legalese/l4-ide#1273)" do
      let src = Text.unlines $
            [ "DECLARE Actor IS ONE OF P, Q, R"
            , "DECLARE Action IS ONE OF x, y, z"
            , "GIVETH A DEONTIC Actor Action"
            , "`three left at 2` MEANS EVALTRACE (PARTY P MUST x WITHIN 5) 0 (LIST (WAITUNTIL 2))"
            , "GIVETH A DEONTIC Actor Action"
            , "`Q beside` MEANS PARTY Q MAY y WITHIN 90"
            , "GIVETH A DEONTIC Actor Action"
            , "`by name` MEANS `three left at 2` RAND `Q beside`"
            , "GIVEN k IS A DEONTIC Actor Action"
            , "GIVETH A BOOLEAN"
            , "`is broken` k MEANS", "  CONSIDER k", "    WHEN FULFILLED THEN FALSE", "    OTHERWISE TRUE" ]
            <> [ "#EVAL " <> Text.replace "@" c rule
               | rule <-
                 -- P acts at 6, a day late, in a guard, in a LEST and in a HENCE
                 [ "EVALTRACE (PARTY R MUST z PROVIDED (`is broken` (EVALTRACE (@) 4 (LIST (EVENT P x 6), (WAITUNTIL 200)))) WITHIN 50) 0 (LIST (EVENT R z 1))"
                 , "EVALTRACE (PARTY R MUST z WITHIN 1 LEST (IF `is broken` (EVALTRACE (@) 4 (LIST (EVENT P x 6), (WAITUNTIL 200))) THEN FULFILLED ELSE BREACH BY R)) 0 (LIST (WAITUNTIL 3))"
                 , "EVALTRACE (PARTY R MUST z WITHIN 50 HENCE (IF `is broken` (EVALTRACE (@) 4 (LIST (EVENT P x 6), (WAITUNTIL 200))) THEN FULFILLED ELSE BREACH BY R)) 0 (LIST (EVENT R z 1))" ]
               , c <- ["`three left at 2`", "`by name`", "`three left at 2` RAND `Q beside`"] ]
            -- a record's own HENCE is a next step too, wherever it stands
            <> [ "#EVAL EVALTRACE (COMMIT `c` IS 1 HENCE " <> c <> ") 20 (LIST (EVENT P x " <> at <> "), (WAITUNTIL 200))"
               | c <- ["`three left at 2`", "`by name`", "(`three left at 2` RAND `Q beside`)"], at <- ["23", "24"] ]
      vs <- map verdictOf <$> runRaw src
      take 9 vs `shouldBe` replicate 9 Fulfilled
      [ if v == Fulfilled then [] else v.vDecisive | v <- drop 9 vs ] `shouldBe` concat (replicate 3 [[], [("P", 23)]])
    it "a duty reused as a next step keeps an edge that is a date, as if it had never been run, and begins a number of days again (legalese/l4-ide#1279)" do
      let june d = "(DATE_FROM_DMY " <> Text.pack (show (d :: Int)) <> " 6 2026)"
          duties =
            [ -- the window's edges are dates, however they are written
              ("to a date", "PARTY P MUST x BEFORE " <> june 30, True)
            , ("ten days from a date", "PARTY P MUST x WITHIN 10 OF " <> june 20, True)
            , ("from a date", "PARTY P MUST x AFTER " <> june 25 <> " WITHIN 5", True)
            , ("to a date, a prohibition with a next step", "PARTY P SHANT x BEFORE " <> june 30 <> " HENCE (PARTY P MUST x WITHIN 3)", True)
              -- and here they are days
            , ("in thirty days", "PARTY P MUST x WITHIN 30", False)
            , ("thirty days from its arming", "PARTY P MUST x WITHIN 30 OF THE ARMING", False)
            , ("in thirty days, not at once", "PARTY P MUST x AFTER 15 WITHIN 15", False) ]
          reached = ["20", "35"] -- days of June: the 35th is 5 July, after every date above
          src = Text.unlines $
            [ "IMPORT daydate"
            , "DECLARE Actor IS ONE OF P, R"
            , "DECLARE Action IS ONE OF x, z"
            , "GIVEN d IS A NUMBER"
            , "GIVETH A NUMBER"
            , "june d MEANS DATE_SERIAL (DATE_FROM_DMY 1 6 2026) PLUS (d MINUS 1)"
            , "GIVEN k IS A DEONTIC Actor Action"
            , "GIVETH A DEONTIC Actor Action"
            , "left k MEANS EVALTRACE k (june 1) (LIST (WAITUNTIL (june 11)))"
            , "GIVEN k IS A DEONTIC Actor Action"
            , "GIVETH A DEONTIC Actor Action"
            , "after k MEANS PARTY R MUST z WITHIN 90 HENCE k" ]
            <> concat [ ["GIVETH A DEONTIC Actor Action", "`" <> n <> "` MEANS " <> d] | (n, d, _) <- duties ]
            <> [ "#EVAL EVALTRACE (after " <> k <> ") (june 1) (LIST (EVENT R z (june " <> at <> ")), (WAITUNTIL (june 200)))"
               | (n, _, _) <- duties, at <- reached, k <- ["`" <> n <> "`", "(left `" <> n <> "`)", "(left (`" <> n <> "` RAND `" <> n <> "`))"] ]
      vs <- map verdictOf <$> runRaw src
      length vs `shouldBe` 3 * length reached * length duties
      let instants v = (v.vEffective, snd <$> take 1 v.vDecisive)
          triples = \ case { (a : b : c : more) -> (instants a, instants b, instants c) : triples more; _ -> [] }
          -- never run before, left by a call, and left by one in a RAND
          asIfNew = [ (b == a, c == a) | (a, b, c) <- triples vs ]
      asIfNew `shouldBe` concat [ map (const (isDate', isDate')) reached | (_, _, isDate') <- duties ]
      -- An act on the 22nd, reached on the 20th: before a window that opens on
      -- the 25th, although one of the first calls ran past that day. And an
      -- opening of 15 days that begins again on the 28th comes after a closing
      -- date of the 30th: the window is impossible, and a note says so
      let window = Text.unlines $
            [ "IMPORT daydate"
            , "DECLARE Actor IS ONE OF P, R"
            , "DECLARE Action IS ONE OF x, z"
            , "GIVEN d IS A NUMBER"
            , "GIVETH A NUMBER"
            , "june d MEANS DATE_SERIAL (DATE_FROM_DMY 1 6 2026) PLUS (d MINUS 1)"
            , "GIVEN k IS A DEONTIC Actor Action", "      d IS A NUMBER"
            , "GIVETH A DEONTIC Actor Action"
            , "left k d MEANS EVALTRACE k (june 1) (LIST (WAITUNTIL (june d)))"
            , "GIVEN k IS A DEONTIC Actor Action"
            , "GIVETH A DEONTIC Actor Action"
            , "after k MEANS PARTY R MUST z WITHIN 90 HENCE k"
            , "GIVETH A DEONTIC Actor Action", "ban MEANS PARTY P SHANT x AFTER " <> june 25 <> " WITHIN 5"
            , "GIVETH A DEONTIC Actor Action", "pay MEANS PARTY P MUST x AFTER " <> june 25 <> " BEFORE " <> june 30
            , "GIVETH A DEONTIC Actor Action", "mixed MEANS PARTY P MUST x AFTER 15 BEFORE " <> june 30 ]
            <> [ "#EVAL EVALTRACE (after " <> k <> ") (june 1) (LIST (EVENT R z (june 20)), (EVENT P x (june 22)), (WAITUNTIL (june 200)))"
               | n <- ["ban", "pay"], k <- [n, "(left " <> n <> " 11)", "(left " <> n <> " 26)"] ]
            <> [ "#EVAL EVALTRACE (after " <> k <> ") (june 1) (LIST (EVENT R z (june 28)), (WAITUNTIL (june 200)))" | k <- ["mixed", "(left mixed 11)"] ]
      results <- runRaw window
      map verdictOf (take 3 results) `shouldBe` replicate 3 Fulfilled
      [ v.vDecisive == [] | v <- map verdictOf (take 3 (drop 3 results)) ] `shouldBe` replicate 3 False
      [ any ("This window closes at" `Text.isInfixOf`) res.notes | res <- drop 6 results ] `shouldBe` [True, True]
    it "a call that counted in plain numbers cannot go on in a trace that counts in dates (legalese/l4-ide#1273)" do
      let src = Text.unlines
            [ "IMPORT daydate"
            , "DECLARE Actor IS ONE OF P"
            , "DECLARE Action IS ONE OF x"
            , "GIVETH A DEONTIC Actor Action"
            , "duty MEANS PARTY P MUST x WITHIN 30"
            , "GIVETH A DEONTIC Actor Action"
            , "`left at 10` MEANS EVALTRACE duty 0 (LIST (WAITUNTIL 10))"
            , "GIVETH A DEONTIC Actor Action"
            , "`left on 10 June` MEANS EVALTRACE duty (DATE_SERIAL (DATE_FROM_DMY 1 6 2026)) (LIST (WAITUNTIL (DATE_SERIAL (DATE_FROM_DMY 10 6 2026))))"
            , "#TRACE `left at 10` AT (DATE_FROM_DMY 20 6 2026) WITH", "  PARTY P DOES x AT (DATE_FROM_DMY 21 6 2026)"
            , "#TRACE `left on 10 June` AT (DATE_FROM_DMY 20 6 2026) WITH", "  PARTY P DOES x AT (DATE_FROM_DMY 1 7 2026)"
            , "#TRACE `left on 10 June` AT (DATE_FROM_DMY 20 6 2026) WITH", "  PARTY P DOES x AT (DATE_FROM_DMY 2 7 2026)"
            -- a run in plain numbers that a guard of a dated trace makes is
            -- one from end to end: P acts at 30, on the last day
            , "GIVEN k IS A DEONTIC Actor Action"
            , "GIVETH A BOOLEAN"
            , "`is done` k MEANS", "  CONSIDER k", "    WHEN FULFILLED THEN TRUE", "    OTHERWISE FALSE"
            , "GIVETH A DEONTIC Actor Action"
            , "`if done` MEANS PARTY P MUST x PROVIDED (`is done` (EVALTRACE `left at 10` 12 (LIST (EVENT P x 30)))) WITHIN 50"
            , "#TRACE `if done` AT (DATE_FROM_DMY 1 6 2026) WITH", "  PARTY P DOES x AT (DATE_FROM_DMY 2 6 2026)" ]
      results <- runRaw src
      [ case res.result of
          Reduction (ReducedErrored e) -> "counted in plain numbers" `Text.isInfixOf` Text.unlines (prettyEvalException e)
          _ -> False
        | res <- results ] `shouldBe` [True, False, False, False]
      [ v == Fulfilled | v <- drop 1 (map verdictOf results) ] `shouldBe` [True, False, True]
    it "but a call cannot start before the one it goes on from ended, and what a duty has left counts from where another rule reaches it (legalese/l4-ide#1273)" do
      let src = Text.unlines $
            [ "DECLARE Actor IS ONE OF P, Q, R"
            , "DECLARE Action IS ONE OF x, y, z"
            , "GIVETH A DEONTIC Actor Action"
            , "`three left at 2` MEANS EVALTRACE (PARTY P MUST x WITHIN 5) 0 (LIST (WAITUNTIL 2))"
            , "GIVETH A DEONTIC Actor Action"
            , "`Q beside` MEANS PARTY Q MUST y WITHIN 90"
            , "GIVETH A DEONTIC Actor Action"
            , "`window` MEANS EVALTRACE (PARTY P MUST x AFTER 4 WITHIN 3) 0 (LIST (WAITUNTIL 2))" ]
            <> [ "#TRACE " <> c <> " AT " <> at <> " WITH" <> foldMap ("\n  " <>) evs
               | (c, at, evs) <-
                 -- due at 5, whichever call says so
                 [ ("`three left at 2`", "4", ["PARTY P DOES x AT 6"])
                 , ("(`three left at 2` RAND `Q beside`)", "4", ["PARTY P DOES x AT 6"])
                 , ("(EVALTRACE `three left at 2` 8 EMPTY)", "9", ["WAITUNTIL 9"])
                 -- open from 4, due at 7
                 , ("`window`", "4", ["PARTY P DOES x AT 8"])
                 -- reached at 20, so due at 23; and at 1, so due at 4
                 , ("(PARTY R MUST z WITHIN 90 HENCE `three left at 2`)", "0", ["PARTY R DOES z AT 20", "PARTY P DOES x AT 24"])
                 , ("(PARTY R MUST z WITHIN 90 HENCE (`Q beside` RAND `three left at 2`))", "0", ["PARTY R DOES z AT 20", "PARTY P DOES x AT 24"])
                 , ("(PARTY R MUST z WITHIN 90 HENCE `three left at 2`)", "0", ["PARTY R DOES z AT 1", "PARTY P DOES x AT 5"])
                 -- a start before 2
                 , ("`three left at 2`", "1", ["PARTY P DOES x AT 6"])
                 , ("(`three left at 2` RAND `Q beside`)", "0", ["PARTY P DOES x AT 6"]) ] ]
      results <- runRaw src
      let vs = map verdictOf results
      [ v.vDecisive | v@Breached {} <- vs ] `shouldBe` map (\ t -> [("P", t)]) [5, 5, 5, 7, 23, 23, 4]
      [ "cannot start again at" `Text.isInfixOf` Text.unlines (prettyEvalException e) | Reduction (ReducedErrored e) <- map (.result) results ]
        `shouldBe` [True, True]
    it "THE DEADLINE in what a contract left waiting is that contract's, and moves with the rest of its time (legalese/l4-ide#1305)" do
      -- P does y on day 1, and the deadline for it was day 5. What is left counts from
      -- that. It is reached on day 20, 19 days after the clock the run stopped at
      let left name step = [ "GIVETH A DEONTIC Actor Action", "`" <> name <> "` MEANS PARTY P MUST y WITHIN 5 HENCE (" <> step <> ")" ]
          src = Text.unlines $
            [ "DECLARE Actor IS ONE OF P, Q, R"
            , "DECLARE Action IS ONE OF x, y, z" ]
            <> left "single" "PARTY P MUST x WITHIN 3 OF THE DEADLINE"
            <> left "both"   "(PARTY P MUST x WITHIN 3 OF THE DEADLINE) RAND (PARTY P MUST z WITHIN 3 OF THE DEADLINE)"
            <> left "group"  "EVERY p IN (LIST P, Q) MUST x WITHIN 3 OF THE DEADLINE ONCE ALL HAVE"
            <> left "guard"  "PARTY P MUST x PROVIDED THE DEADLINE AT MOST 24 WITHIN 7"
            <> left "arming" "PARTY P MUST x WITHIN 8 OF THE ARMING"
            <> [ "#TRACE (PARTY R MUST z WITHIN 90 HENCE (EVALTRACE `" <> c <> "` 0 (LIST (EVENT P y 1)" <> tick <> "))) AT 0 WITH\n  PARTY R DOES z AT 20\n  " <> act
               | c <- ["single", "both", "group", "guard", "arming"]
               , tick <- ["", ", (WAITUNTIL 1)"]
               , act <- ["PARTY P DOES x AT 27", "WAITUNTIL 28"] ]
      results <- runRaw src
      -- due on day 27, whether or not an event looked at the duty on day 1
      [ case v of { Breached {} -> nub (map snd v.vDecisive); _ -> [] } | v <- map verdictOf results ]
        `shouldBe` concat (replicate 10 [[], [27]])
    it "on an EVERY, with ONCE ALL HAVE and with UPON EACH, and a compound beside or inside another" do
      let decls = Text.unlines
            [ "DECLARE Actor IS ONE OF P0, P1, P2"
            , "DECLARE Action IS ONE OF x, y"
            , "members MEANS LIST P0, P1, P2"
            , "GIVEN p IS AN Actor"
            , "GIVETH A NUMBER"
            , "due p MEANS IF p EQUALS P0 THEN 3 ELSE IF p EQUALS P1 THEN 9 ELSE 6"
            , "GIVETH A DEONTIC Actor Action"
            , "`barrier` MEANS EVERY p IN members MUST x WITHIN due p ONCE ALL HAVE HENCE FULFILLED"
            , "GIVETH A DEONTIC Actor Action"
            , "`kept barrier` MEANS EVERY p IN members SHANT x WITHIN 10 ONCE ALL HAVE HENCE FULFILLED"
            , "GIVETH A DEONTIC Actor Action"
            , "`fork` MEANS EVERY p IN members MUST x WITHIN due p UPON EACH HENCE (PARTY p MUST y WITHIN 2)"
            , "GIVETH A DEONTIC Actor Action"
            , "`barrier in a choice` MEANS `barrier` ROR (PARTY P2 MUST y WITHIN 5)"
            , "GIVETH A DEONTIC Actor Action"
            , "`barrier beside` MEANS (PARTY P2 SHANT y WITHIN 20) RAND `barrier`"
            , "" ]
          act p a t = ("(EVENT " <> p <> " " <> a <> " " <> Text.pack (show t) <> ")", t :: Integer)
          tick t = ("(WAITUNTIL " <> Text.pack (show t) <> ")", t)
          -- `barrier` fails at the first event of each; `kept barrier` is still
          -- waiting after a first tick
          failsAtOnce =
            [ [tick 4, tick 7, tick 10]
            , [tick 4, act "P1" "x" 5, tick 10]
            , [act "P0" "x" 5, act "P1" "x" 5, act "P2" "x" 8]
            , [act "P1" "x" 4, act "P2" "x" 4, tick 5]
            , [act "P2" "y" 4, tick 5, act "P2" "x" 6, tick 12] ]
          forkOnly =
            [ [act "P0" "x" 3, act "P1" "x" 3, act "P2" "x" 4]
            , [act "P2" "y" 1, tick 5, act "P2" "x" 6, tick 12]
            , [act "P2" "y" 2, act "P0" "x" 2, act "P0" "y" 3, tick 7, act "P1" "y" 9, tick 30] ]
          -- one rule per trace, so that every case has a name of its own
          named = [ (r <> " " <> Text.pack (show n), r, evs)
                  | (r, traces) <- [ (b, failsAtOnce) | b <- ["barrier", "kept barrier", "barrier in a choice", "barrier beside"] ] <> [("fork", failsAtOnce <> forkOnly)]
                  , (n, evs) <- zip [1 :: Int ..] traces ]
          aliases = Text.unlines (concat [ ["GIVETH A DEONTIC Actor Action", "`" <> n <> "` MEANS `" <> r <> "`"] | (n, r, _) <- named ])
      runs <- c2Runs (decls <> aliases) [ (n, evs) | (n, _, evs) <- named ]
      length [ () | (_, _, one, _) <- runs, "BREACHED" `Text.isInfixOf` one ] > 60 `shouldBe` True
      differ runs `shouldBe` []
    it "on chains of HENCE and LEST whose deadlines count from THE ARMING, THE DEADLINE and THE JOIN" do
      -- an obligation is armed once: the call it goes on in is not when it
      -- was armed. `sale`, a tick at 4, paid at 5 and delivered at 14: the
      -- delivery was due at 12, however the run is cut
      let decls = Text.unlines $
            [ "DECLARE Actor IS ONE OF P0, P1, P2"
            , "DECLARE Action IS ONE OF x, y"
            , "pair MEANS LIST P0, P1" ]
            <> concat [ ["GIVETH A DEONTIC Actor Action", "`" <> n <> "` MEANS " <> c] | (n, c) <- anchored ]
          anchored =
            [ ("sale", "PARTY P0 MUST x WITHIN 10 HENCE (PARTY P1 MUST y WITHIN 12 OF THE ARMING)")
            , ("one down", "PARTY P2 MUST y WITHIN 10 HENCE (PARTY P0 MUST x WITHIN 10 HENCE (PARTY P1 MUST y WITHIN 11 OF THE ARMING))")
            , ("own", "PARTY P0 MUST x WITHIN 6 OF THE ARMING LEST (PARTY P1 MUST y WITHIN 9 OF THE ARMING)")
            , ("deadline", "PARTY P0 MUST x WITHIN 4 LEST (PARTY P1 MUST y WITHIN 10 OF THE DEADLINE)")
            , ("join", "PARTY P0 MUST x WITHIN 10 HENCE (PARTY P1 MUST y WITHIN 9 OF THE JOIN)")
            , ("each", "EVERY p IN pair MUST x WITHIN 10 UPON EACH HENCE (PARTY p MUST y WITHIN 12 OF THE ARMING)")
            , ("beside a breach", "(PARTY P2 MUST x WITHIN 1) RAND (PARTY P0 MUST x WITHIN 10 HENCE (PARTY P1 MUST y WITHIN 12 OF THE ARMING))") ]
          act p a t = ("(EVENT " <> p <> " " <> a <> " " <> Text.pack (show t) <> ")", t :: Integer)
          tick t = ("(WAITUNTIL " <> Text.pack (show t) <> ")", t)
          traces =
            [ [tick 4, act "P0" "x" 5, act "P1" "y" 14]
            , [act "P2" "y" 1, tick 4, act "P0" "x" 5, act "P1" "x" 5, act "P1" "y" 12, act "P0" "y" 13]
            , [tick 3, tick 7, act "P1" "y" 13, tick 20] ]
          named = [ (n <> " " <> Text.pack (show k), n, evs) | (n, _) <- anchored, (k, evs) <- zip [1 :: Int ..] traces ]
          aliases = Text.unlines (concat [ ["GIVETH A DEONTIC Actor Action", "`" <> n <> "` MEANS `" <> r <> "`"] | (n, r, _) <- named ])
      runs <- c2Runs (decls <> aliases) [ (n, evs) | (n, _, evs) <- named ]
      length [ () | (_, _, one, _) <- runs, "BREACHED" `Text.isInfixOf` one ] > 20 `shouldBe` True
      differ runs `shouldBe` []
    it "a group that is waiting for its members at a cut goes on as the group (legalese/l4-ide#1266)" do
      -- the join, its LEST, its own deadline, who has acted and when, and the
      -- deadline and the arming that what follows can count from
      let decls = Text.unlines $
            [ "DECLARE Actor IS ONE OF P0, P1, P2"
            , "DECLARE Action IS ONE OF x, y"
            , "GIVEN p IS AN Actor"
            , "GIVETH A NUMBER"
            , "due p MEANS IF p EQUALS P0 THEN 5 ELSE IF p EQUALS P1 THEN 6 ELSE 8" ]
            <> concat [ ["GIVETH A DEONTIC Actor Action", "`" <> n <> "` MEANS " <> c] | (n, c) <- groups ]
          every modal rest = "EVERY p IN (LIST P0, P1, P2) " <> modal <> " x WITHIN due p ONCE ALL HAVE" <> rest
          signed = " HENCE (PARTY P0 MUST y WITHIN 3)"
          groups =
            [ ("join", every "MUST" signed)
            , ("fallback", every "MUST" (signed <> " LEST (PARTY P1 MUST y WITHIN 2)"))
            , ("own deadline", every "MUST" (" WITHIN 4" <> signed <> " LEST (PARTY P1 MUST y WITHIN 3)"))
            , ("own deadline, no fallback", every "MUST" (" WITHIN 4" <> signed))
            , ("from the group's deadline", every "DO" " WITHIN 7 HENCE (PARTY P0 MUST y WITHIN 1 OF THE DEADLINE)")
            , ("from the latest deadline", every "MUST" " HENCE (PARTY P0 MUST y WITHIN 1 OF THE DEADLINE)")
            , ("from the arming", every "MUST" " HENCE (PARTY P0 MUST y WITHIN 6 OF THE ARMING)")
            , ("permission", every "MAY" signed)
            , ("permission, own deadline", every "MAY" (" WITHIN 4" <> signed <> " LEST (PARTY P1 MUST y WITHIN 3)"))
            , ("ban", every "SHANT" (signed <> " LEST (BREACH BY P0)"))
            , ("in a choice", "(" <> every "MUST" signed <> ") ROR (PARTY P2 MUST y WITHIN 5)")
            , ("beside a ban", "(PARTY P2 SHANT y WITHIN 6) RAND (" <> every "MUST" (signed <> " LEST (BREACH BY P1)") <> ")")
            , ("beside a breach", "(BREACH BY P2) RAND (" <> every "MUST" (signed <> " LEST (BREACH BY P1)") <> ")") ]
          act p a t = ("(EVENT " <> p <> " " <> a <> " " <> Text.pack (show t) <> ")", t :: Integer)
          tick t = ("(WAITUNTIL " <> Text.pack (show t) <> ")", t)
          traces =
            [ [act "P0" "x" 1, act "P1" "x" 2, act "P2" "x" 3, act "P0" "y" 6, tick 12]
            , [act "P0" "x" 1, tick 3, act "P1" "x" 4, act "P0" "y" 4, act "P2" "x" 4]
            , [tick 1, act "P2" "x" 2, act "P2" "y" 5, tick 9, act "P1" "y" 9]
            , [tick 0, act "P1" "x" 6, act "P1" "y" 7, act "P0" "y" 8, tick 20] ]
          named = [ (n <> " " <> Text.pack (show k), n, evs) | (n, _) <- groups, (k, evs) <- zip [1 :: Int ..] traces ]
          aliases = Text.unlines (concat [ ["GIVETH A DEONTIC Actor Action", "`" <> n <> "` MEANS `" <> r <> "`"] | (n, r, _) <- named ])
      runs <- c2Runs (decls <> aliases) [ (n, evs) | (n, _, evs) <- named ]
      length [ () | (_, _, one, _) <- runs, "BREACHED" `Text.isInfixOf` one ] > 100 `shouldBe` True
      length [ () | (_, _, one, _) <- runs, "FULFILLED" == Text.strip one ] > 50 `shouldBe` True
      differ runs `shouldBe` []
    it "a group left waiting and written as the next step of another contract has the time that was left, from there (legalese/l4-ide#1273)" do
      -- the first call ends at 3, and its answer is reached at 20: as one run
      -- of the group that starts 17 later, over the same events 17 later. The
      -- member who had acted has acted, and a deadline that is a date stays
      let rule = Text.unlines
            [ "DECLARE Actor IS ONE OF P0, P1, P2"
            , "DECLARE Action IS ONE OF x, y, z"
            , "GIVEN p IS AN Actor", "GIVETH A NUMBER"
            , "due p MEANS IF p EQUALS P0 THEN 9 ELSE 6"
            , "GIVETH A DEONTIC Actor Action"
            , "`latest` MEANS EVERY p IN (LIST P0, P1) MUST x WITHIN due p ONCE ALL HAVE HENCE (PARTY P0 MUST y WITHIN 1 OF THE DEADLINE) LEST (BREACH BY P2)"
            , "GIVETH A DEONTIC Actor Action"
            , "`own` MEANS EVERY p IN (LIST P0, P1) MUST x WITHIN due p ONCE ALL HAVE WITHIN 5 HENCE (PARTY P0 MUST y WITHIN 1 OF THE DEADLINE) LEST (PARTY P2 MUST y WITHIN 2)"
            , "GIVETH A DEONTIC Actor Action"
            , "`dated` MEANS EVERY p IN (LIST P0, P1) MUST x WITHIN 9 ONCE ALL HAVE WITHIN 0 OF 21 HENCE FULFILLED LEST (PARTY P2 MUST y WITHIN 2)"
            , "GIVETH A DEONTIC Actor Action"
            , "`choice` MEANS (PARTY P2 SHANT y WITHIN 9) ROR (EVERY p IN (LIST P0) DO x WITHIN 3 ONCE ALL HAVE HENCE FULFILLED LEST (BREACH BY P1))" ]
          first = "(LIST (EVENT P0 x 1), (WAITUNTIL 3))"
          asNext g evs = "#EVAL EVALTRACE (PARTY P2 MUST z WITHIN 90 HENCE (EVALTRACE " <> g <> " 0 " <> first <> ")) 0 (LIST (EVENT P2 z 20), " <> evs <> ")"
          later g evs = "#EVAL EVALTRACE " <> g <> " 17 (LIST (EVENT P0 x 18), (WAITUNTIL 20), " <> evs <> ")"
          rests = ["(EVENT P1 x 22), (WAITUNTIL 40)", "(WAITUNTIL 40)", "(EVENT P1 x 23), (EVENT P0 y 23), (WAITUNTIL 40)", "(EVENT P1 x 23)"]
      vs <- map verdictOf <$> runRaw (rule <> Text.unlines (concat [ [asNext g r, later g r] | g <- ["`latest`", "`own`"], r <- rests ]
                                                              <> [asNext "`dated`" "(EVENT P1 x 22), (WAITUNTIL 40)"
                                                                 -- reached before the breach beside the group, so the
                                                                 -- group is all there is: its LEST runs at 1
                                                                 , "#EVAL EVALTRACE (PARTY P2 MUST z WITHIN 90 HENCE (EVALTRACE `choice` 0 (LIST (EVENT P2 y 2)))) 0 (LIST (EVENT P2 z 0), (WAITUNTIL 2))"]))
      let (moved, others) = splitAt 16 vs
          twos = \ case { (a : b : more) -> (a, b) : twos more; _ -> [] }
      length (twos moved) `shouldBe` 8
      [ p | p@(a, b) <- twos moved, a /= b ] `shouldBe` []
      -- the group failed at 21, so the LEST was due by 23, and not by 40
      map (\ v -> (v.vEffective, map snd v.vDecisive)) (take 1 others) `shouldBe` [(Just 23, [23])]
      map (\ v -> (isBreach v, v.vEffective)) (drop 1 others) `shouldBe` [(True, Just 1)]
    it "a group entered after its own deadline fails when it was entered, whatever idle time comes between (legalese/l4-ide#1274)" do
      -- entered at 11. The group's deadline was 3 and the members' 7: THE
      -- DEADLINE is the one that passed first. A prohibition whose window is the
      -- day it is entered on is kept, and its group is joined
      let rule = Text.unlines
            [ "DECLARE Actor IS ONE OF P, Q, R"
            , "DECLARE Action IS ONE OF x, z"
            , "GIVETH A DEONTIC Actor Action"
            , "`lest` MEANS EVERY p IN (LIST P, Q) MUST x WITHIN 7 OF 0 ONCE ALL HAVE WITHIN 3 OF 0 LEST (PARTY R MUST z WITHIN 20 OF THE DEADLINE)"
            , "GIVETH A DEONTIC Actor Action"
            , "`clock` MEANS EVERY p IN (LIST P, Q) MUST x WITHIN 30 ONCE ALL HAVE WITHIN 3 OF 0 LEST (PARTY R MUST z WITHIN 5)"
            , "GIVETH A DEONTIC Actor Action"
            , "`ban` MEANS EVERY p IN (LIST P, Q) SHANT x WITHIN 0 ONCE ALL HAVE WITHIN 3 OF 0 HENCE (PARTY R MUST z WITHIN 5) LEST (BREACH BY P)" ]
          run g evs = "#EVAL EVALTRACE " <> g <> " 11 (LIST " <> evs <> ")"
      vs <- map verdictOf <$> runRaw (rule <> Text.unlines
        [ run g evs | g <- ["`lest`", "`clock`", "`ban`"], evs <- ["(WAITUNTIL 60)", "(WAITUNTIL 11), (WAITUNTIL 60)", "(WAITUNTIL 12), (WAITUNTIL 60)"] ])
      map (\ v -> (v.vEffective, map snd v.vDecisive)) vs
        `shouldBe` (replicate 3 (Just 23, [23]) <> replicate 6 (Just 16, [16]))
    it "what follows a group of prohibitions that is entered too late can start on the day it is entered (legalese/l4-ide#1311)" do
      -- entered at 4. The group's deadline was 2 and its members' windows run
      -- on, so it fails at 4; `z` on that day counts, whatever comes before it on
      -- that day and in whatever call. Where every window is over on the day the
      -- group is entered, it is joined, and the HENCE goes on
      let rule = Text.unlines
            [ "DECLARE Actor IS ONE OF P, Q, R"
            , "DECLARE Action IS ONE OF x, z"
            , "GIVETH A DEONTIC Actor Action"
            , "`ban` MEANS EVERY m IN (LIST P, Q) SHANT x WITHIN 9 OF 0 ONCE ALL HAVE WITHIN 2 OF 0 HENCE (BREACH BY Q) LEST (PARTY R MUST z WITHIN 3)"
            , "GIVETH A DEONTIC Actor Action"
            , "`today` MEANS EVERY m IN (LIST P, Q) SHANT x WITHIN 0 ONCE ALL HAVE WITHIN 2 OF 0 HENCE (PARTY R MUST z WITHIN 3) LEST (BREACH BY Q)"
            , "GIVEN n IS A NUMBER", "GIVETH A NUMBER", "same n MEANS n"
            , "GIVETH A DEONTIC Actor Action"
            , "`never open` MEANS EVERY m IN (LIST P, Q) SHANT x AFTER (same 10) OF 0 WITHIN (same 4) OF 0 ONCE ALL HAVE WITHIN 2 OF 0 HENCE (PARTY R MUST z WITHIN 3) LEST (BREACH BY Q)"
            , "GIVETH A DEONTIC Actor Action"
            , "`bare` MEANS EVERY m IN (LIST P, Q) SHANT x WITHIN 9 OF 0 ONCE ALL HAVE WITHIN 2 OF 0"
            , "GIVETH A DEONTIC Actor Action"
            , "`bare today` MEANS EVERY m IN (LIST P, Q) SHANT x WITHIN 0 ONCE ALL HAVE WITHIN 2 OF 0" ]
          run g evs = "#EVAL EVALTRACE " <> g <> " 4 (LIST " <> evs <> ")"
      vs <- map verdictOf <$> runRaw (rule <> Text.unlines
        [ run "`ban`" "(EVENT R z 4), (WAITUNTIL 90)"
        , run "`ban`" "(WAITUNTIL 4), (EVENT R z 4), (WAITUNTIL 90)"
        , "#EVAL EVALTRACE (EVALTRACE `ban` 4 (LIST (WAITUNTIL 4))) 4 (LIST (EVENT R z 4), (WAITUNTIL 90))"
        , run "`ban`" "(EVENT R z 7)"
        , run "`today`" "(WAITUNTIL 4), (EVENT R z 7)"
        -- a window that would open after it closes is over too
        , run "`never open`" "(EVENT R z 7)", run "`never open`" "(WAITUNTIL 4), (EVENT R z 7)" ])
      vs `shouldBe` replicate 7 Fulfilled
      -- idle time on the day decides nothing: Q's act comes after the group has
      -- failed where the windows run on, and breaks the ban where they are over
      named <- map verdictOf <$> runRaw (rule <> Text.unlines
        [ run g (earlier <> "(EVENT Q x 4), (WAITUNTIL 90)") | g <- ["`bare`", "`bare today`"], earlier <- ["", "(WAITUNTIL 4), "] ])
      -- (the first two name nobody)
      map (\ v -> (v.vEffective, length v.vDecisive)) named `shouldBe` [(Just 4, 0), (Just 4, 0), (Just 4, 1), (Just 4, 1)]
    it "a bare RECALL in a duty that was waiting reads the record of whoever led there, in any call (legalese/l4-ide#1260, case 4)" do
      -- P's record is there and Q's is not, so which of the two acted last
      -- decides whether R's act counts: P, by an act or by a missed deadline;
      -- Q; and nobody, for what follows a group. As the next step of another
      -- contract, whoever acts in that one
      let guarded = "(PARTY R MUST z PROVIDED (RECALL `mine`) EQUALS (JUST TRUE) WITHIN 9)"
          rule = Text.unlines
            [ "IMPORT prelude"
            , "DECLARE Actor IS ONE OF P, Q, R"
            , "DECLARE Action IS ONE OF x, y, z"
            , "GIVEN k IS A DEONTIC Actor Action", "GIVETH A DEONTIC Actor Action"
            , "`noted` k MEANS PARTY P MUST x WITHIN 5 HENCE RECORD `mine` IS TRUE HENCE k"
            , "GIVETH A DEONTIC Actor Action", "`by P` MEANS `noted` (PARTY P MUST y WITHIN 5 HENCE " <> guarded <> ")"
            , "GIVETH A DEONTIC Actor Action", "`by Q` MEANS `noted` (PARTY Q MUST y WITHIN 5 HENCE " <> guarded <> ")"
            , "GIVETH A DEONTIC Actor Action", "`P late` MEANS `noted` (PARTY P MUST y WITHIN 1 LEST " <> guarded <> ")"
            , "GIVETH A DEONTIC Actor Action", "`at once` MEANS `noted` (" <> guarded <> " RAND (PARTY Q MAY y WITHIN 5))"
            , "GIVETH A DEONTIC Actor Action", "`group` MEANS `noted` (EVERY p IN (LIST P, R) MUST z PROVIDED (RECALL `mine`) EQUALS (JUST TRUE) WITHIN 9 ONCE ALL HAVE)" ]
          evs = [ ("(EVENT P x 1)", 1), ("(EVENT P y 2)", 2), ("(EVENT Q y 2)", 2), ("(WAITUNTIL 3)", 3), ("(EVENT P z 4)", 4), ("(EVENT R z 4)", 4) ] :: [(Text.Text, Integer)]
          splits = [ [length evs] ] <> [ [n, length evs - n] | n <- [1 .. length evs - 1] ] <> [ map (const 1) evs ]
          pieces ns = go ns evs where { go (n : more) es = let (a, b) = splitAt n es in a : go more b; go [] _ = [] }
          names = ["`by P`", "`by Q`", "`P late`", "`at once`", "`group`"]
      vs <- map verdictOf <$> runRaw (rule <> Text.unlines [ "#EVAL " <> inCalls n (map (map fst) ps) (map (map snd) ps) | n <- names, ns <- splits, let ps = pieces ns ])
      let answers = \ case { [] -> []; rs -> let (a, b) = splitAt (length splits) rs in a : answers b }
      length vs `shouldBe` length names * length splits
      [ (n, take 1 rs) | (n, rs) <- zip names (answers vs) ]
        `shouldBe` [ ("`by P`", [Fulfilled]), ("`by Q`", take 1 (answers vs !! 1)), ("`P late`", [Fulfilled]), ("`at once`", [Fulfilled]), ("`group`", [Fulfilled]) ]
      (answers vs !! 1) `shouldSatisfy` notElem Fulfilled
      [ (n, rs) | (n, rs) <- zip names (answers vs), any (/= take 1 rs) (map pure rs) ] `shouldBe` []
      reused <- map verdictOf <$> runRaw (rule <> Text.unlines
        [ "#EVAL EVALTRACE (PARTY " <> who <> " MUST x WITHIN 90 HENCE (EVALTRACE `by P` 0 (LIST (EVENT P x 1), (EVENT P y 2)))) 0 (LIST (EVENT " <> who <> " x 20), (EVENT R z 21))"
        | who <- ["P", "Q"] ])
      [ v == Fulfilled | v <- reused ] `shouldBe` [True, False]
    it "a rule that asks whether a contract that went on in a second call is fulfilled gets the answer of one run (legalese/l4-ide#1266)" do
      rs <- runRaw $ Text.unlines
        [ "DECLARE Actor IS ONE OF P, Q"
        , "DECLARE Action IS ONE OF x, y"
        , "GIVETH A DEONTIC Actor Action"
        , "`both` MEANS EVERY p IN (LIST P, Q) MUST x WITHIN 6 ONCE ALL HAVE HENCE FULFILLED"
        , "#EVAL " <> inCalls "`both`" [["(EVENT P x 1)"], ["(EVENT Q x 2)"]] [[1], [2]] <> " EQUALS FULFILLED"
        , "#EVAL " <> inCalls "`both`" [["(EVENT P x 1)", "(EVENT Q x 2)"]] [[1, 2]] <> " EQUALS FULFILLED" ]
      map verdictOf rs `shouldBe` [Other "TRUE", Other "TRUE"]
    it "what a group leaves beside a breach does not stop a later call, and a failed group is weighed in a choice as one run weighs it" do
      let rule = Text.unlines
            [ "DECLARE Actor IS ONE OF P, Q, R"
            , "DECLARE Action IS ONE OF x, y, z"
            , "solo MEANS LIST P"
            , "pair MEANS LIST P, Q"
            -- the group is waiting at the first cut, and its member acts in the
            -- second call: R's breach stands in the third
            , "GIVETH A DEONTIC Actor Action"
            , "`beside` MEANS (PARTY R MUST z WITHIN 0) RAND (EVERY p IN solo MUST x WITHIN 10 ONCE ALL HAVE HENCE FULFILLED)"
            -- the group has failed at the first cut with Q still bound: its
            -- join is over, not lost, so its failure at 5 still ties with R's
            , "GIVETH A DEONTIC Actor Action"
            , "`tied` MEANS (EVERY p IN pair SHANT x WITHIN 10 ONCE ALL HAVE HENCE FULFILLED) ROR (PARTY R MUST z WITHIN 5)"
            -- the group is the open side and is waiting at both cuts: until a
            -- member acts it is what one run holds, so P's failure is kept
            , "GIVETH A DEONTIC Actor Action"
            , "`open group` MEANS (PARTY P SHANT x WITHIN 10) ROR (EVERY p IN LIST R MUST z WITHIN 5 ONCE ALL HAVE HENCE FULFILLED)"
            -- in a choice beside a breach, with a side lost at the instant the
            -- member acts: the breach stands, and nothing asks for the join
            , "GIVETH A DEONTIC Actor Action"
            , "`choice beside` MEANS (PARTY R MUST z WITHIN 0) RAND ((PARTY P SHANT y WITHIN 10) ROR (EVERY p IN solo MUST x WITHIN 5 ONCE ALL HAVE HENCE FULFILLED))"
            -- P's breach at 3 is provisional while the group's side of the
            -- choice may still fail at 3, and it stays so when nobody can tell
            , "GIVETH A DEONTIC Actor Action"
            , "`marked` MEANS (PARTY P SHANT y WITHIN 7) RAND ((EVERY p IN solo SHANT z WITHIN 2 ONCE ALL HAVE HENCE (BREACH BY R)) ROR (PARTY Q MUST x WITHIN 7))"
            , "GIVETH A DEONTIC Actor Action"
            , "`marked alone` MEANS (PARTY R SHANT y WITHIN 20) RAND (EVERY p IN solo MUST x WITHIN 9 ONCE ALL HAVE HENCE (PARTY Q SHANT z WITHIN 5))" ]
          evs = [["(WAITUNTIL 1)"], ["(EVENT P x 2)"], ["(WAITUNTIL 3)"]]
          evs' = [["(EVENT P x 5)"], ["(EVENT P y 5)"], ["(WAITUNTIL 6)"]]
          evs'' = [["(WAITUNTIL 1)"], ["(EVENT P x 5)"], ["(WAITUNTIL 6)"]]
          beside = [["(WAITUNTIL 1)"], ["(EVENT P y 2)", "(EVENT P x 2)"], ["(WAITUNTIL 3)"]]
          marked = [["(WAITUNTIL 1)"], ["(EVENT P y 3)"], ["(EVENT R y 3)"]]
          markedAlone = [["(EVENT Q x 2)"], ["(EVENT R y 4)", "(EVENT P x 4)"], ["(EVENT Q x 4)"]]
      rs <- map verdictOf <$> runRaw (rule <> Text.unlines
        [ "#EVAL " <> inCalls "`beside`" [concat evs] [[1, 2, 3]], "#EVAL " <> inCalls "`beside`" evs [[1], [2], [3]]
        , "#EVAL " <> inCalls "`tied`" [concat evs'] [[5, 5, 6]], "#EVAL " <> inCalls "`tied`" evs' [[5], [5], [6]]
        , "#EVAL " <> inCalls "`open group`" [concat evs''] [[1, 5, 6]], "#EVAL " <> inCalls "`open group`" evs'' [[1], [5], [6]]
        , "#EVAL " <> inCalls "`choice beside`" [concat beside] [[1, 2, 2, 3]], "#EVAL " <> inCalls "`choice beside`" beside [[1], [2, 2], [3]]
        , "#EVAL " <> inCalls "`marked`" [concat marked] [[1, 3, 3]], "#EVAL " <> inCalls "`marked`" marked [[1], [3], [3]]
        , "#EVAL " <> inCalls "`marked alone`" [concat markedAlone] [[2, 4, 4, 4]], "#EVAL " <> inCalls "`marked alone`" markedAlone [[2], [4, 4], [4]] ])
      [ (v.vEffective, v.vDecisive, v.vProvisional) | v@Breached {} <- rs ] `shouldBe`
        concat [ replicate 2 (Just 0, [("R", 0)], False), replicate 4 (Just 5, [("P", 5), ("R", 5)], False)
               , replicate 2 (Just 0, [("R", 0)], False), replicate 2 (Just 3, [("P", 3)], True)
               , replicate 2 (Just 4, [("R", 4)], True) ]
    it "an answer started before the call that gave it ended is what it prints, and not what that call left running" do
      -- `left of either` prints as Q's duty alone. As the HENCE of a duty done
      -- at 1 it is that duty, missed at 1, and P's failure at 5, which no event
      -- of this trace reaches, is nobody's business
      let src = Text.unlines
            [ "DECLARE Actor IS ONE OF P, Q, R"
            , "DECLARE Action IS ONE OF x, y, z"
            , "GIVETH A DEONTIC Actor Action"
            , "`left of either` MEANS EVALTRACE ((PARTY P SHANT x WITHIN 10) ROR (PARTY Q MUST y WITHIN 5)) 0 (LIST (EVENT P x 5))"
            , "GIVETH A DEONTIC Actor Action"
            , "`left of both` MEANS EVALTRACE ((PARTY P SHANT x WITHIN 10) RAND (PARTY Q MUST y WITHIN 5)) 0 (LIST (EVENT P x 5))"
            -- P failed at 1 and the call ended at 5: a start between the two
            -- would count what Q has left from too early
            , "GIVETH A DEONTIC Actor Action"
            , "`left at 5` MEANS EVALTRACE ((PARTY P MUST x WITHIN 1) RAND (PARTY Q MUST y WITHIN 5)) 0 (LIST (WAITUNTIL 5))"
            , "#TRACE (PARTY R MUST z WITHIN 10 HENCE `left of either`) AT 0 WITH", "  PARTY R DOES z AT 1", "  WAITUNTIL 2"
            , "#TRACE (PARTY R MUST z WITHIN 10 HENCE `left of both`) AT 0 WITH", "  PARTY R DOES z AT 1", "  WAITUNTIL 2"
            , "#TRACE (PARTY R MUST z WITHIN 10 HENCE `left at 5`) AT 0 WITH", "  PARTY R DOES z AT 1", "  WAITUNTIL 9"
            , "#TRACE (PARTY R MUST z WITHIN 10 HENCE `left at 5`) AT 0 WITH", "  PARTY R DOES z AT 5", "  WAITUNTIL 9"
            -- a call with no events ended where it started, whether or not
            -- anything looked at that time while it ran
            , "GIVETH A DEONTIC Actor Action"
            , "`P alone` MEANS EVALTRACE (PARTY P MUST x WITHIN 1) 0 (LIST (WAITUNTIL 2))"
            , "GIVETH A DEONTIC Actor Action"
            , "`from 5` MEANS EVALTRACE (`P alone` RAND (PARTY Q MUST y WITHIN 5)) 5 EMPTY"
            , "#TRACE (PARTY R MUST z WITHIN 10 HENCE `from 5`) AT 0 WITH", "  PARTY R DOES z AT 3", "  WAITUNTIL 20"
            , "#TRACE (PARTY R MUST z WITHIN 10 HENCE `from 5`) AT 0 WITH", "  PARTY R DOES z AT 5", "  WAITUNTIL 20"
            -- with no other rule in between it is the same contract, and
            -- cannot start again before then
            , "#TRACE `left at 5` AT 1 WITH", "  WAITUNTIL 9"
            , "#TRACE `from 5` AT 3 WITH", "  WAITUNTIL 20" ]
      results <- runRaw src
      let vs = map verdictOf results
          failures res = case res.result of
            Reduction (Reduced (MkNF (ValBreached r))) -> length (blameList (breachBlame r))
            _ -> 0
      [ (v.vEffective, v.vDecisive) | v@Breached {} <- vs ] `shouldBe`
        [(Just 1, [("Q", 1)]), (Just 5, [("P", 5)]), (Just 1, [("P", 1)]), (Just 1, [("P", 1)]), (Just 1, [("P", 1)]), (Just 1, [("P", 1)])]
      -- how many failures each names: Q's joins the list only in a run that goes on
      take 4 (drop 2 (map failures results)) `shouldBe` [1, 2, 1, 2]
      [ "cannot start again at" `Text.isInfixOf` Text.unlines (prettyEvalException e) | Reduction (ReducedErrored e) <- map (.result) results ] `shouldBe` [True, True]
    it "a duty an earlier call left waiting, handed to another rule, begins there: alone, in a RAND and in an EVERY" do
      -- each is handed off at 20, P's x at 22 arms Q's y, due 12 after its
      -- predecessor began: at 32 and not at 12
      let src = Text.unlines $
            [ "DECLARE Actor IS ONE OF P, Q, R"
            , "DECLARE Action IS ONE OF x, y, z"
            , "solo MEANS LIST P" ]
            <> concat
              [ [ "GIVETH A DEONTIC Actor Action", "`" <> n <> "` MEANS EVALTRACE (" <> c <> ") 0 (LIST (WAITUNTIL 1))"
                , "#TRACE (PARTY R MUST z WITHIN 100 HENCE `" <> n <> "`) AT 0 WITH"
                , "  PARTY R DOES z AT 20", "  PARTY P DOES x AT 22", "  PARTY Q DOES y AT 25", "  PARTY R DOES y AT 25" ]
              | (n, c) <-
                [ ("one", duty)
                , ("two", "(" <> duty <> ") RAND (PARTY R MUST y WITHIN 30)")
                , ("nested", "(PARTY R MUST y WITHIN 30) RAND ((PARTY R MUST y WITHIN 30) ROR (" <> duty <> "))")
                , ("each", "EVERY p IN solo MUST x WITHIN 30 UPON EACH HENCE (PARTY Q MUST y WITHIN 12 OF THE ARMING)") ] ]
          duty = "PARTY P MUST x WITHIN 30 HENCE (PARTY Q MUST y WITHIN 12 OF THE ARMING)"
      vs <- map verdictOf <$> runRaw src
      vs `shouldBe` replicate 4 Fulfilled
    it "a member that acts after its barrier has failed, in a call of its own, does not stop the next call" do
      -- its act has no join to report to any more
      let rule = Text.unlines
            [ "DECLARE Actor IS ONE OF P0, P1, P2"
            , "DECLARE Action IS ONE OF x"
            , "members MEANS LIST P0, P1, P2"
            , "GIVEN p IS AN Actor"
            , "GIVETH A NUMBER"
            , "due p MEANS IF p EQUALS P0 THEN 3 ELSE IF p EQUALS P1 THEN 9 ELSE 6"
            , "GIVETH A DEONTIC Actor Action"
            , "`barrier` MEANS EVERY p IN members MUST x WITHIN due p ONCE ALL HAVE HENCE FULFILLED" ]
          one = inCalls "`barrier`" [["(WAITUNTIL 1)", "(WAITUNTIL 5)", "(EVENT P2 x 6)", "(WAITUNTIL 12)"]] [[1, 5, 6, 12]]
          each = inCalls "`barrier`" [["(WAITUNTIL 1)"], ["(WAITUNTIL 5)"], ["(EVENT P2 x 6)"], ["(WAITUNTIL 12)"]] [[1], [5], [6], [12]]
      [a, b] <- map verdictOf <$> runRaw (rule <> "#EVAL " <> one <> "\n#EVAL " <> each <> "\n")
      isBreach a `shouldBe` True
      b `shouldBe` a
    it "(the control: the trees reach a provisional breach, an error, and a first call that ends with an ROR open and a side of it lost)" do
      runs <- c2Trees s2
      let firsts p = length [ () | (_, _, one, _) <- runs, p one ]
          -- what a first call answers for a tree with an ROR at its root: open,
          -- and without the word, so one side is left out of it
          choices = [ (t, take k evs) | (t@(Node ValROr _ _), evs) <- s2, k <- [1 .. length evs - 1] ]
      vs <- runCases choices
      let sideLost = length [ () | Other v <- vs, not ("error: " `Text.isPrefixOf` v), not (" ROR " `Text.isInfixOf` v) ]
      (firsts ("PROVISIONALLY" `Text.isInfixOf`) > 10, firsts ("error: " `Text.isPrefixOf`) > 10, sideLost > 10) `shouldBe` (True, True, True)

  it "L5: nothing is observed before it took effect" do
    vs <- runCases cs
    for_ (zip [0 :: Int ..] vs) \ (n, v) -> case v of
      Breached {vEffective = Just e, vObserved = Just o} -> (n, e <= o) `shouldBe` (n, True)
      _ -> pure ()
  where
    -- a policy that traces every directive
    tracedPolicy = fullTracePolicy defaultGraphVizOptions
    pairs (a : b : rest) = (a, b) : pairs rest
    pairs _              = []
    -- a compound still waiting keeps its operands in the drafter's order,
    -- so two residuals are compared only as residuals
    settled = \ case
      Other t | "error: " `Text.isPrefixOf` t -> Other t
      Other _ -> Other "still waiting"
      v       -> v
    refused = \ case
      Other t -> "error: " `Text.isPrefixOf` t
      _       -> False
    isBreach = \ case
      Breached {} -> True
      _           -> False
    withoutObservation = \ case
      v@Breached {} -> v {vObserved = Nothing}
      v             -> v
