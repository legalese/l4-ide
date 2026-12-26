{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE PatternSynonyms #-}
-- | When a compound breach happened, and which failure it names: the laws a
-- lost @RAND@ or @ROR@ keeps, checked over a few hundred generated contracts.
--
-- A breach names one failure, with two instants: when it took effect and when
-- it came to light. A @RAND@ is lost at the earliest effective instant of its
-- operands and an @ROR@ at the latest, worked out along the operand tree, and
-- its breach is that of the operand that fixes the instant. Of two that fix it
-- together, the one that came to light first is named, and of two that came to
-- light together too, the left one, for a @RAND@ and for an @ROR@.
--
-- Each case is a tree of @RAND@ / @ROR@ over single obligations, every leaf a
-- different party and action, and a trace of idle @WAITUNTIL@ events and acts.
-- The generator is a fixed linear congruential sequence, so a failure
-- reproduces exactly; the case number is in the test's name.
--
--   * L0 — the instant is the tree's: with nobody acting and the trace past
--     every deadline, a @RAND@ is lost at the earliest deadline below it and
--     an @ROR@ at the latest, worked out inside out, and one event reveals them
--     all, so the breach names the leftmost leaf that sets the instant.
--   * L1 — the order of the operands decides only a tie: the tree and its
--     mirror image (every node's operands swapped) give the same verdict and
--     the same effective instant. (A compound still waiting prints its
--     operands in the order they are written, so two of those are compared
--     only as still waiting.)
--   * L2 — an idle event decides nothing: adding a @WAITUNTIL@ between two
--     events leaves the verdict, the effective instant and the failure named
--     as they were. (The generator writes only @MUST@s; a kept @SHANT@'s
--     @HENCE@, where an idle event used to move the clock, is witnessed in
--     @jl4/examples/ok/breach-clocks.l4@.)
--   * L3 — a breach stays: a trace that is breached at an instant is still
--     breached at that instant when more events follow, and names the same
--     failure. The cases start at 0 to 10, write @WITHIN@s from -10 to 12, so
--     that some deadlines are before the start, and have events from -5 to 20,
--     so that some are before the start. The failure named is the same except
--     in one shape: a @RAND@ with an operand that holds an @ROR@. Such an
--     operand can have lost an alternative and stand open; the @RAND@ is then
--     reported with the other operand's breach, and when a later event ends the
--     @ROR@ at the same instant, the alternative that was shown first is named.
--     @unstable@ marks such a breach provisional and keeps the open operand;
--     here it is dropped, so for that shape the instant is the same and the
--     failure may not be. Of the cases in that shape, the ones whose failure
--     does change are listed in the test, so a new one fails it.
--   * L4 — nothing is observed before it took effect. (That holds for these
--     traces, which start at 0 and have no event stamped earlier. An event
--     stamped before an obligation was entered can reveal a miss that takes
--     effect only when the obligation is entered, as the printed @but was only
--     entered at@ line says.)
--   * L5 — a chain does not depend on its bracketing: of three operands, each
--     missed or declared, with ties, @(a OP b) OP c@ and @a OP (b OP c)@ give
--     the same breach, for @RAND@ and for @ROR@, whether one event reveals them
--     all or separate events do.
--   * L6 — the same of the rule on its own, with the instants given directly,
--     among them an operand with no instant, which comes before every instant.
--
-- What the laws do NOT cover, by design: operands that read one another's
-- records, and an @ROR@'s right operand after the left is fulfilled.
module BreachClocksSpec (spec) where

import Control.Monad (unless)
import Data.Foldable (for_)
import Data.List (nub, sort, sortOn)
import qualified Data.Text as Text
import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import Test.Hspec

import L4.API.VirtualFS (vfsFromList, checkWithImports)
import L4.Evaluate.ValueLazy
import L4.EvaluateLazy
import L4.EvaluateLazy.Machine (emptyEnvironment, pattern ValFulfilled)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.Print (prettyLayout)
import L4.TracePolicy (apiDefaultPolicy)

-- | An obligation tree: a leaf is party/action @i@ due at @d@.
data Tree = Leaf Int Integer | Node RBinOp Tree Tree
  deriving stock (Show)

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
  Node op l r  -> Node op (mirror r) (mirror l)

leaves :: Tree -> [(Int, Integer)]
leaves = \ case
  Leaf i d    -> [(i, d)]
  Node _ l r  -> leaves l ++ leaves r

-- | L0's oracle: the instant a tree with every leaf missed is lost at, and the
-- leaf that names the breach: of the leaves that set the instant, the leftmost,
-- since one event shows every miss.
oracle :: Tree -> (Integer, (Int, Integer))
oracle = \ case
  Leaf i d -> (d, (i, d))
  Node op l r ->
    let (el, nl) = oracle l
        (er, nr) = oracle r
        leftSets = case op of
          ValRAnd -> el <= er
          ValROr  -> el >= er
    in if leftSets then (el, nl) else (er, nr)

-- | The tree as an L4 expression, every node bracketed.
render :: Tree -> Text.Text
render = \ case
  Leaf i d -> missed i d
  Node op l r -> "(" <> render l <> operator op <> render r <> ")"

operator :: RBinOp -> Text.Text
operator = \ case
  ValRAnd -> " RAND "
  ValROr  -> " ROR "

-- | Leaf @i@, a deadline missed with no @LEST@.
missed :: Int -> Integer -> Text.Text
missed i d = "(PARTY P" <> tshow i <> " MUST a" <> tshow i <> " WITHIN " <> tshow d <> ")"

-- | Leaf @i@ with its @LEST@ a declared breach, which takes effect at the
-- deadline.
declared :: Int -> Integer -> Text.Text
declared i d = "(PARTY P" <> tshow i <> " MUST a" <> tshow i <> " WITHIN " <> tshow d <> " LEST BREACH BY P" <> tshow i <> ")"

tshow :: Show x => x -> Text.Text
tshow = Text.pack . show

traceLines :: [Ev] -> [Text.Text]
traceLines = map \ case
  Tick t  -> "  (WAITUNTIL " <> Text.pack (show t) <> ")"
  Act i t -> "  PARTY P" <> Text.pack (show i) <> " DOES a" <> Text.pack (show i) <> " AT " <> Text.pack (show t)

-- | A module with one rule per expression and one #TRACE per (expression,
-- start, trace) triple.
moduleFor :: [(Text.Text, Integer, [Ev])] -> Text.Text
moduleFor cs = Text.unlines $
  [ "DECLARE Actor IS ONE OF P0, P1, P2, P3, P4, P5, P6, P7"
  , "DECLARE Action IS ONE OF a0, a1, a2, a3, a4, a5, a6, a7"
  , "" ]
  <> concat
    [ [ "GIVETH A DEONTIC Actor Action"
      , "`c" <> Text.pack (show n) <> "` MEANS " <> expr
      , ""
      , "#TRACE `c" <> Text.pack (show n) <> "` AT " <> tshow start <> " WITH" ]
      <> (if null evs then ["  (WAITUNTIL " <> tshow start <> ")"] else traceLines evs)
      <> [""]
    | (n, (expr, start, evs)) <- zip [0 :: Int ..] cs ]

-- | What a run reports, reduced to what the laws compare.
data Verdict
  = Breached
      { vKind      :: Text.Text            -- ^ the constructor
      , vNamed     :: (Text.Text, Maybe Rational)
        -- ^ the failure it names: its party, and the deadline of a missed one
      , vEffective :: Maybe Rational
      , vObserved  :: Maybe Rational
      }
  | Fulfilled
  | Other Text.Text                        -- ^ a residual, or anything else, printed
  deriving stock (Eq, Show)

verdictOf :: EvalDirectiveResult -> Verdict
verdictOf res = case res.result of
  Reduction (Reduced (MkNF (ValBreached r))) -> Breached
    { vKind = case r of
        DeadlineMissed {} -> "deadline missed"
        ExplicitBreach {} -> "explicit"
    , vNamed = case r of
        DeadlineMissed _ _ _ p _ d _ -> (prettyLayout p, Just d)
        ExplicitBreach mp _ _        -> (maybe "nobody" prettyLayout mp, Nothing)
    , vEffective = breachEffective r
    , vObserved  = breachObserved r
    }
  Reduction (Reduced (MkNF ValFulfilled)) -> Fulfilled
  Reduction (Reduced nf) -> Other (prettyLayout nf)
  other -> Other (Text.pack (show other))

fixedNow :: UTCTime
fixedNow = UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0)

-- | Run each expression from time 0.
runCases :: [(Text.Text, [Ev])] -> IO [Verdict]
runCases cs = runCasesAt [ (expr, 0, evs) | (expr, evs) <- cs ]

runCasesAt :: [(Text.Text, Integer, [Ev])] -> IO [Verdict]
runCasesAt cs = do
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  case checkWithImports (vfsFromList []) (moduleFor cs) of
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

-- | Where the generated deadlines and event times lie: from @lo@, @span@ values.
data Range = Range { lo :: Integer, span' :: Integer }

-- | A tree of 2 to 5 leaves with deadlines in the range; equal deadlines are
-- common on purpose, since ties are where the order of the operands decides.
genTree :: Range -> Gen -> (Tree, Gen)
genTree deadlines g0 =
  let (k, g1) = below 4 g0
  in go (fromIntegral k + 2) 0 g1
  where
    go :: Int -> Int -> Gen -> (Tree, Gen)
    go 1 i g = let (d, g') = below deadlines.span' g in (Leaf i (d + deadlines.lo), g')
    go n i g =
      let (split, g1) = below (fromIntegral n - 1) g
          nl = fromIntegral split + 1
          (opBit, g2) = below 2 g1
          op = if opBit == 0 then ValRAnd else ValROr
          (l, g3) = go nl i g2
          (r, g4) = go (n - nl) (i + nl) g3
      in (Node op l r, g4)

-- | Some events at distinct times in the range, @fewest@ to @fewest + spread - 1@
-- of them: idle ticks, and acts by leaves of the tree (on time or late).
genTrace :: Range -> Integer -> Integer -> Tree -> Gen -> ([Ev], Gen)
genTrace times fewest spread t g0 =
  let (n, g1) = below spread g0
      (stamps, g2) = distinctTimes (fromIntegral (n + fewest)) [] g1
      (evs, g3) = foldl step ([], g2) (sort stamps)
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
      let (x, g') = below times.span' g
          v = x + times.lo
      in if v `elem` acc then distinctTimes k acc g' else distinctTimes (k - 1) (v : acc) g'

-- | Trees with deadlines in [1, 12] and up to four events in [1, 20], all
-- counted from a start of 0.
generated :: Int -> [(Tree, [Ev])]
generated n = take n (go (Gen 20261009))
  where
    go g = let (t, g1) = genTree (Range 1 12) g
               (evs, g2) = genTrace (Range 1 20) 0 5 t g1
           in (t, evs) : go g2

-- | Cases that start at 0 to 10, with a @WITHIN@ from -10 to 12, so that some
-- deadlines are before the start, and one to four events from -5 to 20, so that
-- some are before the start.
generatedWide :: Int -> [(Integer, Tree, [Ev])]
generatedWide n = take n (go (Gen 20261226))
  where
    go g = let (start, g1) = below 11 g
               (t, g2) = genTree (Range (-10) 23) g1
               (evs, g3) = genTrace (Range (-5) 26) 1 4 t g2
           in (start, t, evs) : go g3

-- | Whether a @RAND@ has an operand that holds an @ROR@: the shape in which a
-- breach can be reported while an @ROR@ is still open (see L3).
openRorShape :: Tree -> Bool
openRorShape = \ case
  Leaf {} -> False
  Node ValRAnd l r -> hasRor l || hasRor r || openRorShape l || openRorShape r
  Node ValROr l r  -> openRorShape l || openRorShape r
  where
    hasRor = \ case
      Leaf {} -> False
      Node ValROr _ _ -> True
      Node ValRAnd l r -> hasRor l || hasRor r

-- | An idle tick halfway between two events of the trace (or before the
-- first), at a time no event has: L2's stutter.
stutter :: [Ev] -> Maybe [Ev]
stutter evs = case sortOn evTime evs of
  [] -> Nothing
  (e : rest) ->
    let ts = 0 : map evTime (e : rest)
        gaps = [ (a, b) | (a, b) <- zip ts (drop 1 ts), b - a >= 2 ]
    in case gaps of
         ((a, _) : _) -> Just (sortOn evTime (Tick (a + 1) : evs))
         []           -> Nothing

-- | L5's operands: three leaves, each missed or declared, due at 1, 2 or 3, so
-- that every tie among them occurs.
chainOperands :: [[Text.Text]]
chainOperands =
  [ [leaf 0 a, leaf 1 b, leaf 2 c]
  | a <- options, b <- options, c <- options ]
  where
    options = [ (kind, d) | kind <- [missed, declared], d <- [1, 2, 3] ]
    leaf i (kind, d) = kind i d

-- | L5's traces: one event reveals every miss, and separate events do.
chainTraces :: [[Ev]]
chainTraces = [[Tick 100], [Tick 2, Tick 4, Tick 100]]

spec :: Spec
spec = describe "a compound breach's report" do
  let cs = generated 240

  it "L0: with nobody acting, the tree decides the instant and the leaf that names the breach" do
    let quiet = [ (t, [Tick 100]) | (t, _) <- take 120 cs ]
    vs <- runCases [ (render t, evs) | (t, evs) <- quiet ]
    for_ (zip3 [0 :: Int ..] quiet vs) \ (n, (t, _), v) -> do
      let (e, (i, d)) = oracle t
      case v of
        Breached {vEffective, vNamed} -> do
          (n, vEffective) `shouldBe` (n, Just (fromInteger e))
          (n, vNamed) `shouldBe` (n, ("P" <> Text.pack (show i), Just (fromInteger d)))
        other -> expectationFailure ("case " <> show n <> ": expected a breach, got " <> show other)

  it "L1: the tree and its mirror image report the same verdict and the same effective instant" do
    let paired = concat [ [(render t, evs), (render (mirror t), evs)] | (t, evs) <- cs ]
    vs <- runCases paired
    for_ (zip [0 :: Int ..] (pairs vs)) \ (n, (a, b)) ->
      (n, settled (instants a)) `shouldBe` (n, settled (instants b))

  it "L2: an idle event between two others changes neither the verdict nor the failure named" do
    let stuttered = [ (n, t, evs, evs') | (n, (t, evs)) <- zip [0 :: Int ..] cs, Just evs' <- [stutter evs] ]
    vs <- runCases (concat [ [(render t, evs), (render t, evs')] | (_, t, evs, evs') <- stuttered ])
    for_ (zip stuttered (pairs vs)) \ ((n, _, _, _), (a, b)) ->
      (n, withoutObservation a) `shouldBe` (n, withoutObservation b)

  it "L3: a trace breached at an instant is still breached at that instant, naming the same failure, when more events follow" do
    let ws = generatedWide 2000
        withMore evs = evs <> [Tick 100]
    vs <- runCasesAt (concat [ [(render t, start, evs), (render t, start, withMore evs)] | (start, t, evs) <- ws ])
    let breached = [ (n, t, a, b) | (n, (_, t, _), (a@Breached {}, b)) <- zip3 [0 :: Int ..] ws (pairs vs) ]
    -- most of the cases are breached as they stand
    length breached `shouldSatisfy` (>= 1000)
    for_ breached \ (n, t, a, b) -> do
      -- still breached at that instant, with the same kind of failure
      (n, kindAndInstant b) `shouldBe` (n, kindAndInstant a)
      -- and the same failure, except where an ROR can have been open (see above)
      unless (openRorShape t) $ (n, named b) `shouldBe` (n, named a)
    -- the exception is not the rule: the cases outside it are many
    length [ () | (_, t, _, _) <- breached, not (openRorShape t) ] `shouldSatisfy` (>= 500)
    -- inside it, the failure named changes in exactly these cases, so that a
    -- new difference is seen
    [ n | (n, t, a, b) <- breached, openRorShape t, named b /= named a ] `shouldBe` [313, 429, 846, 1641]

  it "L4: nothing is observed before it took effect" do
    vs <- runCases [ (render t, evs) | (t, evs) <- cs ]
    for_ (zip [0 :: Int ..] vs) \ (n, v) -> case v of
      Breached {vEffective = Just e, vObserved = Just o} -> (n, e <= o) `shouldBe` (n, True)
      _ -> pure ()

  for_ [(ValRAnd, "RAND"), (ValROr, "ROR")] \ (op, name) ->
    it ("L5: a chain of three operands under " <> name <> " gives the same breach however it is bracketed") do
      let cases' = [ (leftNested, rightNested, evs)
                   | [a, b, c] <- chainOperands
                   , evs <- chainTraces
                   , let leftNested  = "((" <> a <> operator op <> b <> ")" <> operator op <> c <> ")"
                         rightNested = "(" <> a <> operator op <> "(" <> b <> operator op <> c <> "))" ]
      vs <- runCases (concat [ [(l, evs), (r, evs)] | (l, r, evs) <- cases' ])
      length vs `shouldBe` 2 * length cases'
      for_ (zip [0 :: Int ..] (pairs vs)) \ (n, (l, r)) -> do
        (n, l) `shouldBe` (n, r)
        -- every operand is missed by then, so each answer is a breach
        (n, isBreach l) `shouldBe` (n, True)
      -- the cases are not all one answer: ties among the three operands name
      -- each of them, and the instants differ
      length (nub [ v.vNamed | v@Breached {} <- vs ]) `shouldSatisfy` (>= 6)
  -- The rule that picks the breach, on its own, with the instants given
  -- directly. An operand with no instant (a declared breach whose hand-off clock
  -- was not a number) comes before every instant, so it is among the triples.
  for_ [(ValRAnd, "RAND"), (ValROr, "ROR")] \ (op, name) -> do
    let operand :: Int -> Maybe Rational -> ReasonForBreach Int
        operand i at = ExplicitBreach (Just i) Nothing (fmap (\ t -> Timing {effective = t, observed = t}) at)
        partyOf = \ case
          ExplicitBreach p _ _ -> p
          DeadlineMissed {}    -> Nothing
        bracketings (ta, tb, tc) =
          let a = operand 0 ta
              b = operand 1 tb
              c = operand 2 tc
          in (partyOf (combineBreach op (combineBreach op a b) c), partyOf (combineBreach op a (combineBreach op b c)))
        options = [Nothing, Just 1, Just 2, Just 3]
        triples = [ (x, y, z) | x <- options, y <- options, z <- options ]
    it ("L6: a chain of three operands under " <> name <> " gives the same breach with the instants given directly") do
      for_ (zip [0 :: Int ..] triples) \ (n, ts) -> let (l, r) = bracketings ts in (n, l) `shouldBe` (n, r)
      -- each operand is named by some triple, so the comparison is not of one answer
      length (nub (map (fst . bracketings) triples)) `shouldBe` 3
    it ("L6: under " <> name <> ", of two that took effect together the one shown first is named, and the left one if they were shown together") do
      let shown :: Int -> Rational -> Rational -> ReasonForBreach Int
          shown i at seen = ExplicitBreach (Just i) Nothing (Just Timing {effective = at, observed = seen})
      partyOf (combineBreach op (shown 0 5 9) (shown 1 5 7)) `shouldBe` Just 1
      partyOf (combineBreach op (shown 0 5 7) (shown 1 5 9)) `shouldBe` Just 0
      partyOf (combineBreach op (shown 0 5 7) (shown 1 5 7)) `shouldBe` Just 0
      -- the instants it took effect decide before the instants it was shown
      partyOf (combineBreach op (shown 0 5 7) (shown 1 6 3)) `shouldBe` (case op of ValRAnd -> Just 0; ValROr -> Just 1)
    it ("L6: under " <> name <> ", an operand with no instant comes before every instant, and two of them tie") do
      -- a RAND takes the earlier, so the operand with no instant; an ROR takes
      -- the later, so the dated one; two with no instant tie, and the left one
      -- is named, for a RAND and for an ROR
      let (noInstantFirst, noInstantSecond, bothNone) = case op of
            ValRAnd -> (Just 0, Just 1, Just 0)
            ValROr  -> (Just 1, Just 0, Just 0)
      partyOf (combineBreach op (operand 0 Nothing) (operand 1 (Just 1))) `shouldBe` noInstantFirst
      partyOf (combineBreach op (operand 0 (Just 1)) (operand 1 Nothing)) `shouldBe` noInstantSecond
      partyOf (combineBreach op (operand 0 Nothing) (operand 1 Nothing)) `shouldBe` bothNone
  where
    pairs (a : b : rest) = (a, b) : pairs rest
    pairs _              = []
    isBreach = \ case
      Breached {} -> True
      _           -> False
    -- the instants and kind of a verdict, without which failure it names
    instants = \ case
      v@Breached {} -> v {vNamed = ("", Nothing), vObserved = Nothing}
      v             -> v
    -- a compound still waiting keeps its operands in the drafter's order,
    -- so two residuals are compared only as residuals
    settled = \ case
      Other _ -> Other "still waiting"
      v       -> v
    kindAndInstant = \ case
      Breached {vKind, vEffective} -> Just (vKind, vEffective)
      _                            -> Nothing
    named = \ case
      Breached {vNamed} -> Just vNamed
      _                 -> Nothing
    withoutObservation = \ case
      v@Breached {} -> v {vObserved = Nothing}
      v             -> v
