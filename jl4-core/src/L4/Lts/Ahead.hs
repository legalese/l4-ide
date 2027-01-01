-- | What a contract can still come to: the steps of "L4.Lts.WhatIf" taken one
-- after another, each act that is owed, done at once, and each deadline
-- passing.
--
-- Nothing here reads a rule. A situation is the trace with more events, run
-- again, and what it can lead to is what the run says. An act is tried as early
-- as it can be done, now and after each deadline, and for one value where its
-- party chooses one. A way to fulfilment is one whatever was not tried. That
-- everything ends in breach is said only where nothing else could be:
-- 'speaksForAll', and only of a contract whose duties are all 'plain', since an
-- act that is no use now may be later where a duty has a window that opens, or
-- a condition that reads when the act is done.
--
-- The way in which everybody does what they must is followed first, and then
-- the others by how many deadlines pass in them. So a contract that can be
-- fulfilled is seen to be after a few situations, however many there are.
module L4.Lts.Ahead
  ( Ahead (..)
  , lookAhead
  , aheadMostOwed
  ) where

import Base
import Data.IntMap.Strict (IntMap)
import qualified Data.IntMap.Strict as IntMap
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Optics (cosmosOf, gplate, toListOf)

import L4.Annotation (emptyAnno)
import L4.EvaluateLazy.DeonticStep (DeonticStep (..), StepOutcome (..))
import L4.Lts.Marking (Blame (..), Countdown (..), LiveNorm (..), NormPlacement (..))
import L4.Lts.WhatIf hiding (Operand (Open))
import L4.Syntax
import qualified L4.TypeCheck as TC
import L4.TypeCheck.Environment.TH (builtinUri)
import L4.TypeCheck.Types (CheckEntity (..))

-- | What was seen from a position in progress. A path is the steps taken, each
-- with what it did.
data Ahead = MkAhead
  { ahLooked    :: !Int
    -- ^ how many situations were looked at, this one included
  , ahFinished  :: !Bool
    -- ^ there was no other to look at
  , ahPlain     :: !Bool
    -- ^ every duty of the contract is 'plain'; where not, 'ahDoomed' and
    -- 'ahDeadEnds' have nothing
  , ahFulfilled :: !(Maybe [Outcome])
    -- ^ a path that ends fulfilled, with as few missed deadlines as any seen
  , ahDoomed    :: !(Maybe (Set Text))
    -- ^ whatever is done or not done, it ends in breach, and by whom, if every
    -- breach says so
  , ahDeadEnds  :: ![[Outcome]]
    -- ^ the paths after which that is so, though one step earlier it was not
  , ahCrowded   :: !Int
    -- ^ how many situations had more than 'aheadMostOwed' obligations in force,
    -- so that no step was tried from them
  }

-- | The most obligations in force that a situation may have for its steps to be
-- tried. Each step is the whole contract run again, and there are about as many
-- steps as obligations, so what a situation costs grows with the square of their
-- number; a contract whose obligations double would otherwise be followed until
-- the memory was full.
aheadMostOwed :: Int
aheadMostOwed = 100

-- | What a situation can still come to.
data Fate
  = Fulfils ![Outcome]
  | Doomed !(Set (Maybe Text))
  | Open
    -- ^ not known: a step was not tried, or was tried for one value of many, or
    -- leads to a situation that was not looked at; or nobody has to do anything

data Situation = MkSituation
  { siPath   :: ![Outcome]
  , siBefore :: !Int
  , siNext   :: ![(Outcome, Maybe Int)]
    -- ^ each step there is, and the situation it leads to if it ends nothing
  }

-- | Look ahead of a trace in progress, at so many situations at most. The
-- first is the one the caller has looked at already.
lookAhead :: Closed -> Int -> Rig -> Trace -> EnabledSet -> IO Ahead
lookAhead closed most rig tr start = nearer rig tr start >>= fmap summary . visit IntMap.empty Map.empty 1 0 (0, 0, 0) 0 []
 where
  -- the queue is in the order of deadlines passed, then steps taken
  visit :: IntMap Situation -> Map (Int, Int, Int) (Int, [Outcome]) -> Int -> Int -> (Int, Int, Int) -> Int -> [Outcome] -> [Outcome] -> IO (Bool, Int, IntMap Situation)
  visit seen queue unused crowded (missed, steps, here) before path outcomes = next seen' queue' unused' crowded
   where
    (unused', numbered) = mapAccumL (\n o -> case o.ocVerdict of Advancing _ -> (n + 1, (o, Just n)); _ -> (n, (o, Nothing))) unused outcomes
    seen' = IntMap.insert here (MkSituation path before numbered) seen
    queue' = Map.union queue (Map.fromList [ ((missed + fromEnum (isDeadline o), steps + 1, n), (here, path <> [o])) | (o, Just n) <- numbered ])

  next seen queue unused crowded = case Map.minViewWithKey queue of
    Nothing -> pure (crowded == 0, crowded, seen)
    Just (((missed, steps, here), (before, path)), queue')
      -- a situation not looked into counts against the number as one that is,
      -- since finding out that it is crowded is a run of the contract too
      | IntMap.size seen + crowded >= most -> pure (False, crowded, seen)
      | otherwise -> uncurry (enabledSetUpTo closed aheadMostOwed) (after' path) >>= \case
          Nothing -> next seen queue' unused crowded
          Just (Left _) -> next seen queue' unused (crowded + 1)
          Just (Right es) -> uncurry nearer (after' path) es >>= visit seen queue' unused crowded (missed, steps, here) before path

  -- the trace with these steps as events, and a module that has it
  after' path =
    ( rig { rigModule = MkModule a uri (MkSection sa sn saka sg (decls <> [Directive emptyAnno directive])) }
    , tr { trDirective = directive, trEvents = events } )
   where
    MkModule a uri (MkSection sa sn saka sg decls) = rig.rigModule
    events = tr.trEvents <> [ hypotheticalExpr h | o <- path, Right h <- [o.ocCandidate.cdHypothetical] ]
    directive = Contract emptyAnno tr.trContract tr.trStart events

  -- A deadline passes and the clock moves on, which can be past the whole time of
  -- a duty that begins at that deadline: then nobody had the chance to do it. Such
  -- a step is taken again, to a moment that no duty begun since has ended by. A
  -- breach can hide the end of a shorter one, so that is looked at again each time,
  -- and a step that still passes over one after so many tries says nothing.
  nearer rig' tr' es = for es.esOutcomes (again (20 :: Int))
   where
    again tries o = case (o.ocCandidate.cdKind, o.ocCandidate.cdHypothetical) of
      (TickPast d _, Right (Tick t))
        | ended : _ <- sort [ e | Expired _ e <- map (.dsOutcome) o.ocSteps, e > d, e >= clock, e < t ] ->
            if tries == 0
              then pure o { ocVerdict = Untried "a duty that began when the deadline passed was over before it could be tried" }
              else tryCandidate rig' tr' es.esPosition o.ocCandidate { cdHypothetical = Right (Tick (max clock ((d + ended) / 2))) } >>= again (tries - 1)
      _ -> pure o
    clock = es.esPosition.posClock

  summary (finished, crowded, seen) = MkAhead
    { ahLooked = IntMap.size seen
    , ahFinished = finished
    , ahCrowded = crowded
    , ahPlain = certain
    , ahFulfilled = case fate 0 of Fulfils path -> Just path; _ -> Nothing
    , ahDoomed = case fate 0 of Doomed who -> Just (fromMaybe Set.empty (traverseSet who)); _ -> Nothing
    , ahDeadEnds =
        [ si.siPath
        | (i, si) <- IntMap.toList seen, i /= 0
        , Doomed _ <- [fate i], not (isDoomed (fate si.siBefore))
        , not (any isChoice si.siPath) ]
    }
   where
    fate i = IntMap.findWithDefault Open i fates
    -- a step leads to a situation with a higher number
    fates = IntMap.foldrWithKey (\i si known -> IntMap.insert i (fateOf known si) known) IntMap.empty seen
    isDoomed = \case Doomed _ -> True; _ -> False
    traverseSet who = Set.fromList <$> sequence (Set.toList who)

  certain = plain rig tr.trContract

  fateOf known si
    | path : _ <- sortOn (\p -> (length (filter isDeadline p), length p)) [ p | Fulfils p <- each ] = Fulfils path
    -- time ends a situation only where a deadline does
    | certain, any isDeadline [ o | (o, _) <- si.siNext ], Just whos <- traverse (\case Doomed who -> Just who; _ -> Nothing) each = Doomed (Set.unions whos)
    | otherwise = Open
   where
    each = [ ofStep o child | (o, child) <- si.siNext, not (changesNothing o) ]
    ofStep o child = case (o.ocVerdict, child >>= (`IntMap.lookup` known)) of
      (Discharging, _) -> Fulfils [o]
      (_, Just (Fulfils path)) -> Fulfils (o : path)
      (Breaching b, _) | speaksForAll o -> Doomed (Set.singleton b.blParty)
      (_, Just d@(Doomed _)) | speaksForAll o -> d
      _ -> Open

  isDeadline o = case o.ocCandidate.cdKind of TickPast _ _ -> True; _ -> False
  -- an act with a part its party chooses, tried for one choice
  isChoice o = isJust o.ocCandidate.cdBound
  -- Whether the step stands for every way to take it. The moment of an act
  -- matters when it starts a deadline next to one that is running: which of the
  -- two comes first depends on it. One the run has not met yet is a new one.
  speaksForAll o = not (isChoice o) && (isDeadline o || case o.ocVerdict of
    Advancing after -> let new = map starts after in not (or new) || and new
    _ -> True)
  starts = \case
    Created {} -> True
    InEffect n | UnforcedDeadline _ _ <- n.lnDue -> True
    _ -> False
  changesNothing o = case o.ocVerdict of PassedOver _ -> True; _ -> False

-- | Is the contract written with nothing but duties of one named party, due
-- @WITHIN@ a time from when they begin, and their @HENCE@, @LEST@, @PROVIDED@,
-- @RAND@ and @ROR@? Of those, an act that is passed over now is passed over at
-- any other moment too, and the moment of an act matters only as 'lookAhead'
-- says. @AFTER@, @BEFORE@, @EVERY@, @ONCE@, @UNTIL@, @EXPIRES@, a deadline counted from
-- another event, @THE TIME OF THE ACTION@ and the ledger are not among them, and
-- a contract of another file is not read, so it counts as one that has them.
plain :: Rig -> Expr Resolved -> Bool
plain rig contract = go Set.empty [contract]
 where
  go _ [] = True
  go seen (e : rest)
    | any special parts || any foreign' names = False
    | otherwise = go (seen <> Set.fromList new) (mapMaybe (`Map.lookup` definitions) new <> rest)
   where
    parts = toListOf (cosmosOf (gplate @(Expr Resolved))) e
    names = nubOrd (map getUnique (toListOf (gplate @Resolved) e))
    new = filter (`Set.notMember` seen) names

  definitions = Map.fromList
    [ (getUnique n, body) | MkDecide _ _ (MkAppForm _ n _ _) body <- toListOf (gplate @(Decide Resolved)) rig.rigModule ]

  special = \case
    Regulative _ d -> not (plainDuty d)
    Ended {} -> True
    Lifecycle {} -> True
    ReadCell {} -> True
    ReadNorm {} -> True
    Record {} -> True
    _ -> False
  plainDuty d = isNothing d.opens && isNothing d.until && isNothing d.join
    && (case d.subject of Party {} -> True; _ -> False)
    && (case d.due of Nothing -> True; Just (MkDeadline _ _ Nothing) -> True; _ -> False)

  -- a name of another module that stands for a contract, or makes one
  MkModule _ here _ = rig.rigModule
  foreign' u = u.moduleUri `notElem` [here, builtinUri] && case entity u of
    Just (KnownTerm ty _) -> ofContracts Set.empty ty
    _ -> False
  ofContracts seen ty = flip any (toListOf (gplate @Resolved) ty) \r ->
    let v = getUnique r
     in v == TC.contractUnique || Set.notMember v seen && case entity v of
          Just (KnownType _ _ (Just synonym)) -> ofContracts (Set.insert v seen) synonym
          _ -> False
  entity u = snd <$> Map.lookup u rig.rigEntityInfo
